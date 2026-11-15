#!/usr/bin/env python3
"""Bounded JSONL/lease/spill correctness and measured process memory."""
import importlib.util
import json
import os
import resource
import subprocess
import sys
import tempfile
import time
import threading
from contextlib import closing
from decimal import Decimal
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from splitjson_libpq import Connection,DatabaseError
from splitjson_json import loads,dumps
from splitjson_runner import RunnerLease,TransactionSpool
from splitjson_stream import row_stream,equal_streams
root=Path(__file__).resolve().parents[1]
def module(name):
    spec=importlib.util.spec_from_file_location(name,root/'scripts'/('splitjson-'+name+'.py'));m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m);return m
portable=module('portability')

def ok(v,label):
    if not v: raise AssertionError(label)
    print('PASS:',label,flush=True)
def value(db,sql,params=()): return next(iter(db.execute(sql,params)[0].values()))

if len(sys.argv)>1 and sys.argv[1]=='--measure':
    count=int(sys.argv[2]);path=sys.argv[3]
    peak=[0];stop=threading.Event()
    with Connection() as db:
        db.execute("SET work_mem='64kB';SET temp_file_limit='64MB'")
        backend=int(value(db,'SELECT pg_backend_pid()'))
        temp_before=int(value(db,"SELECT temp_bytes FROM pg_stat_database WHERE datname=current_database()"))
        def monitor():
            while not stop.is_set():
                try:
                    raw=Path('/proc/'+str(backend)+'/status').read_text()
                    for line in raw.splitlines():
                        if line.startswith('VmRSS:'): peak[0]=max(peak[0],int(line.split()[1]))
                except OSError: pass
                stop.wait(.01)
        thread=threading.Thread(target=monitor);thread.start()
        try: portable.export_relation(db,'public.bounded_'+str(count),path)
        finally: stop.set();thread.join()
        server_temp=int(value(db,"SELECT temp_bytes FROM pg_stat_database WHERE datname=current_database()"))
    print(json.dumps({'rows':count,'client_peak_rss_kib':resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,'server_backend_peak_rss_kib':peak[0],'server_temp_bytes_delta':server_temp-temp_before,'file_bytes':os.stat(path).st_size}));sys.exit(0)

with Connection() as db,Connection() as other,tempfile.TemporaryDirectory(prefix='pg_splitjson-bounded.') as temporary:
    db.execute('CREATE EXTENSION IF NOT EXISTS pg_splitjson')
    # Exact arbitrary precision JSON plus typed values, SQL NULL and JSON null.
    ok(loads(dumps({'n':Decimal('123456789012345678901234567890.12345678901234567890')}))['n']==Decimal('123456789012345678901234567890.12345678901234567890'),'portable JSON encoder never rounds through Python float')
    db.execute("SELECT splitjson.create_table('public.exact_portable','[[\"n\"]]','{\"typed\":\"numeric(38,18)\",\"a\":\"integer[]\"}')")
    db.execute("INSERT INTO exact_portable VALUES(1,'{\"n\":123456789012345678901234567890.12345678901234567890,\"null\":null}', '[0:1]={1,2}',12345678901234567890.123456789012345678),(2,'{}',NULL,NULL)")
    path=temporary+'/exact.jsonl';portable.export_relation(db,'exact_portable',path)
    ok(os.stat(path).st_mode&0o777==0o600,'export permissions are 0600')
    portable.import_relation(db,'public.exact_imported',path)
    ok(equal_streams(row_stream(db,'exact_portable'),row_stream(other,'exact_imported')),'streamed import preserves exact JSON numerics, array bounds and SQL/JSON null')
    bad=temporary+'/bad.jsonl';data=Path(path).read_bytes();Path(bad).write_bytes(data.replace(b'12345678901234567890.123456789012345678',b'12345678901234567890.123456789012345679'))
    try: portable.import_relation(db,'public.bad_imported',bad)
    except ValueError: pass
    else: raise AssertionError('corrupt stream accepted')
    ok(value(db,"SELECT to_regclass('public.bad_imported')::text") is None,'checksum failure creates no target')
    # Re-check after an actual database insertion failure: all batches and DDL
    # roll back together, rather than exposing a partial imported relation.
    with open(path,'rb') as source: manifest,count,_=portable.scan(source,8*1024*1024)
    import hashlib
    lines=[portable.canonical({'manifest':manifest})]
    row=loads(data.splitlines()[1])
    lines += [portable.canonical(row),portable.canonical(row)]
    digest=hashlib.sha256(b''.join(lines)).hexdigest();Path(bad).write_bytes(b''.join(lines)+portable.canonical({'footer':{'rows':2,'sha256':digest}}))
    try: portable.import_relation(db,'public.duplicate_import',bad,batch_rows=1)
    except DatabaseError as error: ok(error.state=='23505','duplicate in later import batch raises native constraint error')
    else: raise AssertionError('duplicate accepted')
    ok(value(db,"SELECT to_regclass('public.duplicate_import')::text") is None,'late batch failure rolls back the entire import and target DDL')
    # Closing a partial single-row stream cancels/drains its connection.
    with closing(db.iterate('SELECT i FROM generate_series(1,100000)i')) as stream: next(stream)
    ok(value(db,'SELECT 1')=='1','cancelled stream leaves connection ready for a new command')
    try:
        with closing(db.iterate("SELECT repeat('x',4096) value",max_row_bytes=1024)) as stream: next(stream)
    except ValueError: pass
    else: raise AssertionError('oversize row accepted')
    ok(value(db,'SELECT 1')=='1','oversize result is rejected and drained')
    with RunnerLease(db,'test040:exclusive',seconds=1) as first:
        try:
            with RunnerLease(other,'test040:exclusive'): raise AssertionError('second runner accepted')
        except DatabaseError as error: ok(error.state=='55006','same task cannot be claimed by two live runners')
        time.sleep(1.05)
        try: first.check()
        except DatabaseError as error: ok(error.state=='55000','expired token cannot renew')
        else: raise AssertionError('expired runner renewed')
        try:
            with RunnerLease(other,'test040:exclusive'): raise AssertionError('expired live owner was stolen')
        except DatabaseError as error: ok(error.state=='55006','live expired backend keeps exclusive lock until release/disconnect')
    with RunnerLease(other,'test040:exclusive') as second:
        try: db.execute('SELECT splitjson._runner_check($1,$2)',['test040:exclusive',first.token])
        except DatabaseError as error: ok(error.state=='55000','old backend/token cannot operate after ownership transfer')
        else: raise AssertionError('old owner accepted')
        second.check()
    spool=TransactionSpool(1024,4096,temporary)
    try:
        spool.append('x'*2048);ok(spool.spilled,'source transaction spills after configured memory threshold')
        try: spool.append('x'*3000)
        except ValueError: pass
        else: raise AssertionError('spill limit ignored')
    finally: spool.close()
    ok(not list(Path(temporary).glob('pg_splitjson-tx.*')),'private spill leaves no named file after close')
    # A separate backend gives a deterministic LRU test without inspecting any
    # private counters. All 129 actors inherit the same business-view grant.
    db.execute("CREATE ROLE stats040_group;SELECT splitjson.create_table('public.stats040','[[\"n\"]]');INSERT INTO stats040 VALUES(1,'{\"n\":1}');SELECT splitjson.grant_access('stats040','stats040_group','write')")
    with Connection() as diagnostic:
        diagnostic.execute('SET splitjson.track_execution=on')
        for i in range(1,130):
            actor='stats040_'+str(i)
            db.execute('CREATE ROLE '+actor+';GRANT stats040_group TO '+actor)
            diagnostic.execute('SET ROLE '+actor)
            diagnostic.execute("SELECT splitjson.get_field('stats040',1,ARRAY['n'])")
            diagnostic.execute('RESET ROLE')
        diagnostic.execute('SET ROLE stats040_1')
        stats=loads(value(diagnostic,"SELECT splitjson.session_stats('stats040')"))
        ok(stats['capacity']==128 and stats['calls']==0,'129 role/view entries evict the oldest at the documented 128-entry bound')
        diagnostic.execute('RESET ROLE;SET ROLE stats040_129')
        stats=loads(value(diagnostic,"SELECT splitjson.reset_session_stats('stats040')"))
        ok(stats['calls']==1 and loads(value(diagnostic,"SELECT splitjson.session_stats('stats040')"))['calls']==0,'reset returns the old snapshot and clears the retained role entry')
        diagnostic.execute("SET splitjson.track_execution=off;SELECT splitjson.get_field('stats040',1,ARRAY['n'])")
        stats=loads(value(diagnostic,"SELECT splitjson.session_stats('stats040')"))
        ok(not stats['enabled'] and stats['calls']==0,'disabled tracking leaves execution counters unchanged')
    reports=[]
    for count in (200,2000):
        db.execute('SELECT splitjson.create_table($1,$2::jsonb)',['public.bounded_'+str(count),'[["n"]]'])
        db.execute('INSERT INTO public.bounded_'+str(count)+" SELECT i,jsonb_build_object('n',i,'cold',(SELECT string_agg(md5(b::text),'') FROM generate_series(1,256)b)) FROM generate_series(1,$1::integer)i",[count])
        process=subprocess.run([sys.executable,__file__,'--measure',str(count),temporary+'/'+str(count)+'.jsonl'],stdout=subprocess.PIPE,stderr=subprocess.PIPE,universal_newlines=True,check=True)
        report=json.loads(process.stdout.strip());reports.append(report);print(json.dumps(report),flush=True)
    ok(reports[1]['client_peak_rss_kib']<reports[0]['client_peak_rss_kib']+16*1024,'tenfold export size adds less than 16 MiB peak client RSS')
    ok(all(r['server_backend_peak_rss_kib']>0 for r in reports),'both exports sampled a real PostgreSQL backend RSS')
    ok(reports[1]['server_backend_peak_rss_kib']<reports[0]['server_backend_peak_rss_kib']+32*1024,'tenfold export size adds less than 32 MiB server backend RSS')
    ok(reports[1]['file_bytes']>8*reports[0]['file_bytes'],'memory comparison uses a substantially larger real export')
print('0.4.0 bounded portability/leases/spill assertions passed.',flush=True)
