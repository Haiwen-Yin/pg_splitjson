#!/usr/bin/env python3
"""Check retained cold/catalog data and a pending decoder stream across PG minor upgrade."""
import importlib.util
import json
import os
import sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from splitjson_libpq import Connection,DatabaseError

def value(db,sql,params=()):return next(iter(db.execute(sql,params)[0].values()))
def ok(v,label):
    if not v:raise AssertionError(label)
    print('PASS:',label,flush=True)
def snapshot(db):
    storage=value(db,"SELECT storage_name FROM splitjson._tables WHERE view_name='public.minor_docs'")
    return {'rows':db.execute('SELECT id,doc::text,tenant,amount::text FROM minor_docs ORDER BY id'),
            'revisions':db.execute("SELECT id,splitjson.row_revision('minor_docs',id) token FROM minor_docs ORDER BY id"),
            'cold':db.execute('SELECT id,cold::text,minor_pointer($1::regclass,id) pointer FROM '+storage+' ORDER BY id',[storage]),
            'toast':value(db,'SELECT minor_toast($1::regclass)::text',[storage]),
            'api_oids':db.execute("SELECT oid::text,oid::regprocedure::text signature FROM pg_proc WHERE pronamespace='splitjson'::regnamespace ORDER BY oid"),
            'compound':db.execute('SELECT view_name,index_name,spec::text FROM splitjson._compound_indexes ORDER BY view_name,index_name')}

stage=sys.argv[1]
with Connection() as db:
    if stage=='prepare':
        ok(value(db,'SHOW server_version_num')=='180006','seed server is exactly PG18.6')
        db.execute('CREATE EXTENSION pg_splitjson;CREATE EXTENSION pageinspect;CREATE ROLE minor_actor')
        db.execute("SELECT splitjson.create_table('public.minor_docs','[[\"n\"],[\"state\"],[\"items\",0,\"n\"]]','{\"tenant\":\"name\",\"amount\":\"numeric(20,4)\"}')")
        db.execute("INSERT INTO minor_docs(id,doc,tenant,amount) SELECT i,jsonb_build_object('n',i,'state','ready','items','[{\"n\":1},{\"n\":2}]'::jsonb,'body',(SELECT string_agg(md5(b::text),'') FROM generate_series(1,4096)b)),'minor_actor',12.3456 FROM generate_series(1,2)i")
        db.execute("SELECT splitjson.create_compound_index('minor_docs','minor_compound','{\"keys\":[{\"path\":[\"state\"],\"kind\":\"text\",\"collation\":\"C\"},{\"path\":[\"n\"],\"kind\":\"numeric\"}],\"include\":[\"id\"]}')")
        db.execute("SELECT splitjson.enable_rls('minor_docs');SELECT splitjson.set_policy('minor_docs','tenant','all',ARRAY['minor_actor'],'tenant=current_user','tenant=current_user',false);SELECT splitjson.grant_access('minor_docs','minor_actor','write')")
        db.execute('''CREATE FUNCTION minor_pointer(t regclass,i bigint) RETURNS text LANGUAGE plpgsql AS $$
        DECLARE v text;p bytea;BEGIN EXECUTE format('SELECT ctid::text FROM %s WHERE id=$1',t) INTO v USING i;
        SELECT t_attrs[2] INTO p FROM heap_page_item_attrs(get_raw_page(t::text,split_part(trim(both '()' from v),',',1)::bigint),t,false) WHERE lp=split_part(trim(both '()' from v),',',2)::int;
        RETURN encode(p,'hex');END $$''')
        db.execute('''CREATE FUNCTION minor_toast(t regclass) RETURNS text LANGUAGE plpgsql AS $$
        DECLARE toast regclass;v text;BEGIN SELECT reltoastrelid::regclass INTO toast FROM pg_class WHERE oid=t;
        EXECUTE format('SELECT md5(string_agg(chunk_id::text||'':''||chunk_seq::text||'':''||encode(chunk_data,''hex''),'','' ORDER BY chunk_id,chunk_seq)) FROM %s',toast) INTO v;RETURN v;END $$''')
        # Keep a completed snapshot and pending source WAL across the minor
        # restart, so the old decoder binary must resume actual hot updates.
        db.execute("SELECT splitjson.create_table('public.minor_source','[[\"n\"]]');INSERT INTO minor_source VALUES(1,'{\"n\":1,\"body\":\"retained\"}')")
        job=int(value(db,"SELECT splitjson.prepare_online_migration('minor_source','public.minor_target','[[\"n\"],[\"new\"]]')"))
        spec=importlib.util.spec_from_file_location('minor_migration',Path(__file__).resolve().parents[1]/'scripts/splitjson-migrate.py');runner=importlib.util.module_from_spec(spec);spec.loader.exec_module(runner)
        runner.Migration(db,job).copy()
        db.execute("SELECT splitjson.increment_field('minor_source',1,ARRAY['n'])")
        db.execute('CREATE TABLE minor_retained(snapshot jsonb,job bigint)')
        db.execute('INSERT INTO minor_retained VALUES($1::jsonb,$2::bigint)',[json.dumps(snapshot(db)),job])
        print('PG18.6 fixture saved with exact rows/tokens/cold pointers/chunks/OIDs/index registry and pending decoder WAL.',flush=True)
    elif stage=='verify':
        ok(value(db,'SHOW server_version_num')=='180007','retained PGDATA now runs exactly PG18.7')
        ok(value(db,"SELECT extversion FROM pg_extension WHERE extname='pg_splitjson'")=='0.4.0','extension catalog stays at 0.4.0 without ALTER EXTENSION')
        before=json.loads(value(db,'SELECT snapshot FROM minor_retained'))
        ok(snapshot(db)==before,'rows, types, revisions, cold bytes/pointers/chunks, API OIDs and compound registration survive the minor upgrade unchanged')
        ok(all(len(r['pointer'])==36 for r in before['cold']),'retained fixture uses real external 18-byte TOAST pointers')
        db.execute('SET ROLE minor_actor')
        ok(value(db,'SELECT count(*) FROM minor_docs')=='2','retained RLS/ACL allows the original application role')
        db.execute("SELECT * FROM splitjson.update_rows('minor_docs','[{\"id\":2,\"operations\":[{\"op\":\"increment\",\"path\":[\"n\"]}]},{\"id\":1,\"operations\":[{\"op\":\"increment\",\"path\":[\"n\"]}]}]')")
        try:db.execute('SELECT * FROM splitjson._tables')
        except DatabaseError as error:ok(error.state=='42501','minor upgrade does not expose private storage to the application role')
        else:raise AssertionError('private metadata exposed')
        db.execute('RESET ROLE')
        after=snapshot(db)
        ok(after['cold']==before['cold'] and after['toast']==before['toast'],'indexed multi-row hot updates on PG18.7 reuse retained PG18.6 cold bytes/pointers/chunks')
        ok(value(db,"SELECT sum((doc->>'n')::numeric) FROM minor_docs")=='5','retained numeric hot updates compute the expected result')
        job=int(value(db,'SELECT job FROM minor_retained'))
        spec=importlib.util.spec_from_file_location('minor_migration',Path(__file__).resolve().parents[1]/'scripts/splitjson-migrate.py');runner=importlib.util.module_from_spec(spec);spec.loader.exec_module(runner)
        task=runner.Migration(db,job);result=task.advance()
        ok(value(db,"SELECT doc->>'n' FROM minor_target")=='2','PG18.6-built decoder replays pre-upgrade committed WAL on PG18.7')
        db.execute("SELECT splitjson.increment_field('minor_source',1,ARRAY['n'])")
        completed=task.complete()
        ok(completed['rows_equal'] and value(db,"SELECT doc->>'n' FROM minor_target")=='3','post-upgrade WAL and exact fenced cutover work with the old decoder library')
        db.execute("SELECT splitjson.set_field('minor_docs',1,ARRAY['cold_new'],'true');SELECT splitjson.delete_field('minor_docs',1,ARRAY['items','0'])")
        ok(value(db,"SELECT doc#>>'{items,0,n}' FROM minor_docs WHERE id=1")=='2','nonhot and structural array repacking remains correct after minor upgrade')
        db.execute('SELECT splitjson.check_all(true)')
        print('PG18.6 -> PG18.7 retained-data/old-library compatibility checks passed.',flush=True)
    else:raise ValueError('expected prepare or verify')
