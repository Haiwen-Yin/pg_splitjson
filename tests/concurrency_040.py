#!/usr/bin/env python3
"""Combined physical and concurrent contracts for multi-row native writes."""
import json
import os
import sys
import threading
from concurrent.futures import ThreadPoolExecutor
sys.path.insert(0,os.path.join(os.path.dirname(__file__),'..','scripts'))
from splitjson_libpq import Connection,DatabaseError


def ok(result,label):
    if not result: raise AssertionError(label)
    print('PASS:',label,flush=True)
def value(db,sql,params=()): return next(iter(db.execute(sql,params)[0].values()))
def change(ids,expected=None):
    return json.dumps([dict(id=i,operations=[dict(op='increment',path=['n'])],**({'expected_revision':expected} if expected else {})) for i in ids])


with Connection() as db:
    db.execute('CREATE EXTENSION IF NOT EXISTS pageinspect')
    db.execute("SELECT splitjson.create_table('public.concurrent_batch','[[\"n\"],[\"s\"]]','{\"tenant\":\"text\"}')")
    db.execute("INSERT INTO concurrent_batch SELECT i,jsonb_build_object('n',0,'s','start','cold',(SELECT string_agg(md5(b::text),'') FROM generate_series(1,2048)b)),'tenant' FROM generate_series(1,2)i")
    db.execute("SELECT splitjson.create_compound_index('concurrent_batch','concurrent_multi_idx','{\"keys\":[{\"path\":[\"n\"],\"kind\":\"numeric\"},{\"path\":[\"s\"],\"kind\":\"text\"}],\"include\":[\"id\"]}')")
    storage=value(db,"SELECT storage_name FROM splitjson._tables WHERE view_name='public.concurrent_batch'")
    db.execute('''CREATE FUNCTION pointer040(p_table regclass,p_id bigint) RETURNS text LANGUAGE plpgsql AS $$
    DECLARE t text;b bigint;l integer;p bytea;
    BEGIN EXECUTE format('SELECT ctid::text FROM %s WHERE id=$1',p_table) INTO t USING p_id;
    b:=split_part(trim(both '()' from t),',',1)::bigint;l:=split_part(trim(both '()' from t),',',2)::integer;
    SELECT t_attrs[2] INTO p FROM heap_page_item_attrs(get_raw_page(p_table::text,b),p_table,false) WHERE lp=l;
    RETURN encode(p,'hex'); END $$''')
    def pointers(): return db.execute('SELECT id,pointer040($1::regclass,id) p FROM '+storage+' ORDER BY id',[storage])
    toast=value(db,'SELECT reltoastrelid::regclass::text FROM pg_class WHERE oid=$1::regclass',[storage])
    def chunks(): return value(db,"SELECT md5(string_agg(chunk_id::text||':'||chunk_seq::text||':'||encode(chunk_data,'hex'),',' ORDER BY chunk_id,chunk_seq)) FROM "+toast)
    before_ptr=pointers();before_chunks=chunks()
    ok(all(len(r['p'])==36 for r in before_ptr),'real 18-byte external cold TOAST pointers')
    db.execute('CREATE TABLE write_audit040(id bigint)')
    db.execute('''CREATE FUNCTION audit040() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN INSERT INTO public.write_audit040 VALUES(NEW.id);RETURN NEW;END $$''')
    db.execute('CREATE TRIGGER audit040 AFTER UPDATE ON '+storage+' FOR EACH ROW EXECUTE FUNCTION audit040()')
    # This trigger would catch even assigning an unchanged cold value.
    db.execute('''CREATE FUNCTION reject_cold040() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'unexpected cold assignment'; END $$''')
    db.execute('CREATE TRIGGER reject_cold040 BEFORE UPDATE OF cold ON '+storage+' FOR EACH ROW EXECUTE FUNCTION reject_cold040()')
    request=json.dumps([{'id':i,'operations':[{'op':'increment','path':['n']},{'op':'set','path':['s'],'value':'changed'}]} for i in (2,1)])
    result=db.execute('SELECT * FROM splitjson.update_rows($1::regclass,$2::jsonb)',['concurrent_batch',request])
    ok([r['id'] for r in result]==['2','1'],'request order survives ascending row-lock acquisition')
    ok(value(db,'SELECT count(*) FROM write_audit040')=='2','two hot operations produce exactly one physical UPDATE per row')
    db.execute('TRUNCATE write_audit040')
    barrier=threading.Barrier(4)
    def worker(number):
        with Connection() as own:
            barrier.wait()
            for _ in range(25): own.execute('SELECT * FROM splitjson.update_rows($1::regclass,$2::jsonb)',['concurrent_batch',change([2,1] if number%2 else [1,2])])
    with ThreadPoolExecutor(max_workers=4) as pool: list(pool.map(worker,range(4)))
    ok(value(db,"SELECT bool_and((doc->>'n')::numeric=101) FROM concurrent_batch")=='t','opposite-order clients complete 200 locked increments without loss/deadlock')
    ok(value(db,'SELECT count(*) FROM write_audit040')=='200','concurrent batches preserve one physical UPDATE per changed row')
    ok(pointers()==before_ptr and chunks()==before_chunks,'indexed compound hot batches preserve raw cold pointers and every TOAST chunk')
    token=value(db,"SELECT splitjson.row_revision('concurrent_batch',1)");barrier=threading.Barrier(2)
    def conditional(_):
        with Connection() as own:
            barrier.wait()
            try: own.execute('SELECT * FROM splitjson.update_rows($1::regclass,$2::jsonb)',['concurrent_batch',change([1],token)]);return 'ok'
            except DatabaseError as error: return error.state
    with ThreadPoolExecutor(max_workers=2) as pool: results=list(pool.map(conditional,range(2)))
    ok(sorted(results)==['40001','ok'],'two concurrent expected revisions allow one winner')
    with Connection() as locker:
        locker.execute('BEGIN');locker.execute('SELECT id FROM '+storage+' WHERE id=1 FOR UPDATE')
        db.execute("SET lock_timeout='100ms'")
        rev=value(db,"SELECT splitjson.row_revision('concurrent_batch',1)")
        route=json.loads(value(db,"SELECT splitjson.explain_update('concurrent_batch',1,'[{\"op\":\"increment\",\"path\":[\"n\"]}]')"))
        ok(route['route']=='hot-only' and value(db,"SELECT splitjson.row_revision('concurrent_batch',1)")==rev,'diagnostics take no row write lock and allocate no revision')
        try: db.execute('SELECT * FROM splitjson.update_rows($1::regclass,$2::jsonb)',['concurrent_batch',change([1])])
        except DatabaseError as error: ok(error.state=='55P03','native external lock timeout propagates')
        else: raise AssertionError('expected row lock timeout')
        locker.execute('ROLLBACK');db.execute('RESET lock_timeout')
    # Establish an old read snapshot, then change hot-slot presence concurrently.
    db.execute('DROP TRIGGER reject_cold040 ON '+storage)
    with Connection() as reader:
        reader.execute('BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY')
        first=value(reader,"SELECT splitjson.explain_update('concurrent_batch',2,'[{\"op\":\"set\",\"path\":[\"n\"],\"value\":5}]')")
        db.execute("SELECT splitjson.delete_field('concurrent_batch',2,ARRAY['n'])")
        old=value(reader,"SELECT splitjson.explain_update('concurrent_batch',2,'[{\"op\":\"set\",\"path\":[\"n\"],\"value\":5}]')")
        ok(old==first and json.loads(old)['route']=='hot-only','explanation honors the statement/transaction MVCC snapshot')
        reader.execute('COMMIT')
    route=json.loads(value(db,"SELECT splitjson.explain_update('concurrent_batch',2,'[{\"op\":\"set\",\"path\":[\"n\"],\"value\":5}]')"))
    ok(route['route']=='repack','a later snapshot observes the advisory route changing')
    db.execute("SELECT * FROM splitjson.update_rows('concurrent_batch','[{\"id\":2,\"operations\":[{\"op\":\"set\",\"path\":[\"n\"],\"value\":5}]}]')")
    ok(value(db,"SELECT doc->>'n' FROM concurrent_batch WHERE id=2")=='5','execution re-evaluates missing hot slots and repacks correctly')
    db.execute('SELECT splitjson.check_table($1::regclass,true)',['concurrent_batch'])
print('0.4.0 physical/concurrency/MVCC assertions passed.',flush=True)
