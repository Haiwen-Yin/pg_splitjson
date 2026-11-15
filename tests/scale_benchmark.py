#!/usr/bin/env python3
"""Equivalent indexed/RLS/partition/maintenance cases and batch/stat costs."""
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from splitjson_libpq import Connection
from benchmark_metrics import summarize
pgbin=Path(os.environ['PG_SPLITJSON_LAB_BIN']);root=Path(__file__).resolve().parents[1]
seconds=int(os.environ.get('PG_SPLITJSON_SCALE_SECONDS','4'));maintenance=int(os.environ.get('PG_SPLITJSON_MAINTENANCE_SECONDS','60'));repetitions=3;scale=200

def value(db,sql,params=()): return next(iter(db.execute(sql,params)[0].values()))

def bench(db,label,sql,reset,work,rep,*,duration=None,role=None,rows_per_commit=1):
    reset()
    script=Path(work)/'work.sql';script.write_text(sql)
    for old in Path(work).glob('pgbench_log.*'):old.unlink()
    config=[str(pgbin/'pgbench'),'-n','-M','prepared','--random-seed=42','-D','scale='+str(scale),'-c','4','-j','4','-T',str(duration or seconds),'-l','--sampling-rate=1','-f',str(script)]
    if role:config+=['-U',role]
    # Fixed resets, vacuum and checkpoint are outside measured WAL/time.
    warm=config.copy();warm.remove('-l');warm.remove('--sampling-rate=1');warm[warm.index('-T')+1]='1'
    subprocess.run(warm,cwd=work,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=True)
    reset()
    before=value(db,'SELECT pg_current_wal_insert_lsn()::text')
    monitor=subprocess.Popen([sys.executable,str(root/'scripts/benchmark_monitor.py'),os.environ['PG_SPLITJSON_LAB_DATA'],str(Path(work)/'monitor.json')],stdout=subprocess.DEVNULL)
    try: run=subprocess.run(config,cwd=work,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,universal_newlines=True)
    finally:monitor.terminate();monitor.wait(timeout=10)
    if run.returncode:raise RuntimeError('pgbench scenario failed: '+label)
    wal=int(value(db,'SELECT pg_wal_lsn_diff(pg_current_wal_insert_lsn(),$1::pg_lsn)::bigint',[before]))
    metrics=summarize(line for log in Path(work).glob('pgbench_log.*') for line in log.read_text().splitlines())
    tps=re.search(r'^tps = ([0-9.]+)',run.stdout,re.M)
    metrics.update(case=label,repetition=rep,tps=float(tps[1]),wal_bytes=wal,wal_per_commit=wal/metrics['samples'],rows_per_commit=rows_per_commit)
    metrics.update(json.loads((Path(work)/'monitor.json').read_text()))
    total=int(value(db,"SELECT sum((doc->>'counter')::numeric) FROM "+('scale_split' if label.startswith('split_') else 'scale_native')))
    if total!=metrics['samples']*rows_per_commit:raise AssertionError('committed increment count differs from pgbench samples: '+label)
    metrics['verified_increment_sum']=total
    print(json.dumps(metrics,sort_keys=True),flush=True)
    if metrics['failed'] or metrics['skipped']:raise AssertionError('benchmark failures/skips')

with Connection() as admin:
    admin.execute('CREATE DATABASE splitjson_scale_benchmark')
with Connection('dbname=splitjson_scale_benchmark') as db,tempfile.TemporaryDirectory(prefix='pg_splitjson-scale.') as work:
    os.environ['PGDATABASE']='splitjson_scale_benchmark'
    db.execute('CREATE EXTENSION pg_splitjson')
    version=value(db,"SELECT extversion FROM pg_extension WHERE extname='pg_splitjson'")
    db.execute('CREATE ROLE scale_bench_actor LOGIN')
    payload="(SELECT string_agg(md5(b::text),'') FROM generate_series(1,512)b)"
    db.execute('CREATE TABLE scale_seed(id bigint,doc jsonb,tenant name)')
    db.execute("INSERT INTO scale_seed SELECT i,jsonb_build_object('counter',0,'state','new','payload',"+payload+"),'scale_bench_actor' FROM generate_series(1,200)i")
    for profile in ('indexed','rls','partition'):
        if profile=='partition':
            db.execute("SELECT splitjson.create_partitioned_table('public.scale_split','[[\"counter\"],[\"state\"]]','{\"tenant\":\"name\"}','{\"strategy\":\"hash\",\"modulus\":4}')")
            db.execute('CREATE TABLE scale_native(id bigint PRIMARY KEY,doc jsonb NOT NULL,tenant name) PARTITION BY HASH(id)')
            for i in range(4):db.execute('CREATE TABLE scale_native_'+str(i)+' PARTITION OF scale_native FOR VALUES WITH (MODULUS 4,REMAINDER '+str(i)+')')
        else:
            db.execute("SELECT splitjson.create_table('public.scale_split','[[\"counter\"],[\"state\"]]','{\"tenant\":\"name\"}')")
            db.execute('CREATE TABLE scale_native(id bigint PRIMARY KEY,doc jsonb NOT NULL,tenant name) WITH(fillfactor=70)')
        db.execute('ALTER TABLE scale_native ALTER COLUMN doc SET STORAGE EXTERNAL')
        db.execute("SELECT splitjson.create_path_index('scale_split','scale_counter_idx',ARRAY['counter'],'numeric')")
        db.execute("CREATE INDEX scale_native_counter_idx ON scale_native(((doc->>'counter')::numeric))")
        storage=value(db,"SELECT storage_name FROM splitjson._tables WHERE view_name='public.scale_split'")
        role=None
        if profile=='rls':
            db.execute("SELECT splitjson.enable_rls('scale_split');SELECT splitjson.set_policy('scale_split','tenant','all',ARRAY['scale_bench_actor'],'tenant=current_user','tenant=current_user',false);SELECT splitjson.grant_access('scale_split','scale_bench_actor','write')")
            db.execute('GRANT SELECT,UPDATE ON scale_native TO scale_bench_actor;ALTER TABLE scale_native ENABLE ROW LEVEL SECURITY;CREATE POLICY tenant ON scale_native TO scale_bench_actor USING(tenant=current_user) WITH CHECK(tenant=current_user)')
            role='scale_bench_actor'
        def reset():
            db.execute('TRUNCATE '+storage+',scale_native')
            db.execute('INSERT INTO scale_split SELECT * FROM scale_seed;INSERT INTO scale_native SELECT * FROM scale_seed')
            db.execute('VACUUM(ANALYZE) '+storage);db.execute('VACUUM(ANALYZE) scale_native');db.execute('CHECKPOINT')
        print(json.dumps({'profile':profile,'version':version,'rows':scale,'duration':seconds,'maintenance_seconds':maintenance,'clients':4,'repetitions':repetitions,'payload_chars':16384,'indexes':'equivalent_numeric_counter'}),flush=True)
        split="\\set id random(1,:scale)\nSELECT splitjson.increment_field('scale_split',:id,ARRAY['counter']);\n"
        native="\\set id random(1,:scale)\nUPDATE scale_native SET doc=jsonb_set(doc,'{counter}',to_jsonb((doc->>'counter')::numeric+1),false) WHERE id=:id;\n"
        for rep in range(1,repetitions+1):
            bench(db,'split_'+profile,split,reset,work,rep,role=role);bench(db,'native_'+profile,native,reset,work,rep,role=role)
        if profile=='indexed':
            bench(db,'split_maintenance',split,reset,work,1,duration=maintenance)
            bench(db,'native_maintenance',native,reset,work,1,duration=maintenance)
            print(json.dumps({'maintenance_before_vacuum':db.execute("SELECT relname,n_dead_tup,n_tup_upd,n_tup_hot_upd,autovacuum_count FROM pg_stat_user_tables WHERE schemaname IN ('public','splitjson_storage') ORDER BY relname")}),flush=True)
            db.execute('VACUUM(ANALYZE) '+storage);db.execute('VACUUM(ANALYZE) scale_native');db.execute('SELECT splitjson.check_table(\'scale_split\',true)')
            if version=='0.4.0':
                for setting in ('off','on'):
                    statement="BEGIN;SET LOCAL splitjson.track_execution="+setting+";SELECT splitjson.increment_field('scale_split',1,ARRAY['counter']);COMMIT;\n"
                    for rep in range(1,repetitions+1):bench(db,'split_stats_'+setting,statement,reset,work,rep)
                for size in (1,10,100):
                    changes=json.dumps([{'id':i,'operations':[{'op':'increment','path':['counter']}]} for i in range(1,size+1)])
                    statement="SELECT * FROM splitjson.update_rows('scale_split','"+changes+"'::jsonb);\n"
                    for rep in range(1,repetitions+1):bench(db,'split_batch_'+str(size),statement,reset,work,rep,rows_per_commit=size)
        db.execute("SELECT splitjson.drop_table('scale_split');DROP TABLE scale_native")
print('Scale/RLS/partition/maintenance benchmark counts verified.',flush=True)
