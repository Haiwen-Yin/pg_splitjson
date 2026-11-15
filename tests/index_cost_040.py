#!/usr/bin/env python3
"""Measure WAL records for equal hot writes with zero/single/compound indexes."""
import json
import sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from splitjson_libpq import Connection

def value(db,sql): return next(iter(db.execute(sql)[0].values()))
def wal(db):
    db.execute('SELECT pg_stat_force_next_flush()')
    return int(value(db,'SELECT wal_bytes FROM pg_stat_wal'))

with Connection() as db:
    db.execute('CREATE EXTENSION IF NOT EXISTS pg_splitjson')
    db.execute("SET stats_fetch_consistency=none")
    db.execute("CREATE FUNCTION public.index_cost040(t regclass) RETURNS void LANGUAGE plpgsql AS $$ BEGIN FOR i IN 1..1000 LOOP PERFORM splitjson.increment_field(t,1+(i%100),ARRAY['counter']); END LOOP; END $$")
    for arm in ('plain','single','compound'):
        table='public.index_cost040_'+arm
        db.execute("SELECT splitjson.create_table($1,'[[\"counter\"],[\"state\"]]')",[table])
        db.execute("SELECT splitjson.declare_path_type($1::regclass,'[\"counter\"]','numeric')",[table])
        if arm=='single':db.execute("SELECT splitjson.create_path_index($1::regclass,'cost040_single',ARRAY['counter'],'numeric')",[table])
        if arm=='compound':db.execute("SELECT splitjson.create_compound_index($1::regclass,'cost040_compound','{\"keys\":[{\"path\":[\"state\"],\"kind\":\"text\",\"collation\":\"C\"},{\"path\":[\"counter\"],\"kind\":\"numeric\"}],\"include\":[\"id\"]}')",[table])
        for rep in range(1,4):
            storage=value(db,"SELECT storage_name FROM splitjson._tables WHERE view_name='"+table+"'")
            db.execute('TRUNCATE '+storage)
            db.execute('INSERT INTO '+table+" SELECT i,jsonb_build_object('counter',0,'state','new','body',(SELECT string_agg(md5(b::text),'') FROM generate_series(1,512)b)) FROM generate_series(1,100)i")
            db.execute('VACUUM(ANALYZE) '+storage);db.execute('CHECKPOINT')
            before=wal(db)
            db.execute('SELECT public.index_cost040($1::regclass)',[table])
            delta=wal(db)-before
            if int(value(db,'SELECT sum((doc->>\'counter\')::numeric) FROM '+table))!=1000:raise AssertionError('index WAL workload lost increments')
            print(json.dumps({'arm':arm,'repetition':rep,'changed_rows':1000,'wal_record_bytes':delta,'wal_record_bytes_per_changed_row':delta/1000,'metric':'pg_stat_wal.wal_bytes; committed 1000-update transaction; includes lab background WAL; excludes segment padding'}),flush=True)
        db.execute('SELECT splitjson.check_table($1::regclass,true)',[table])
    print('0.4.0 index WAL workload counts and consistency passed.',flush=True)
