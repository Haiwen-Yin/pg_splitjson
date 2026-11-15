#!/usr/bin/env python3
"""Journalled cross-database lifecycle, recovery and retained source fences."""
import importlib.util
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from splitjson_libpq import Connection,DatabaseError
spec=importlib.util.spec_from_file_location('replica040',Path(__file__).resolve().parents[1]/'scripts/splitjson-replication.py');runner=importlib.util.module_from_spec(spec);spec.loader.exec_module(runner)
lab=os.environ['PG_SPLITJSON_LAB_ROOT'];assert re.fullmatch('/tmp/pg_splitjson-lab.[A-Za-z0-9]+',lab)
source_conninfo='host=%s port=%s user=%s dbname=%s'%(os.environ['PGHOST'],os.environ['PGPORT'],os.environ['PGUSER'],os.environ['PGDATABASE'])
target_conninfo='host=%s/runtime/subscriber-socket port=65421 user=%s dbname=postgres'%(lab,os.environ['PGUSER'])
def ok(v,label):
    if not v: raise AssertionError(label)
    print('PASS:',label,flush=True)

if len(sys.argv)>1 and sys.argv[1]=='--die':
    with Connection() as source,Connection(target_conninfo) as target:
        runner.start(source,target,sys.argv[2],sys.argv[3],source_conninfo,phase_hook=lambda phase:os._exit(74) if phase=='slot_created_unrecorded' else None)
    raise AssertionError('crash point not reached')

class Interrupted(Exception): pass
with Connection() as source,Connection(target_conninfo) as target:
    for a,b in (('repl_source','repl_target'),('repl_part_source','repl_part_target')):
        runner.detach(source,target,a,b)
    ok(runner.value(source,"SELECT count(*) FROM pg_replication_slots WHERE slot_name LIKE 'sj_rep_%'")=='0','detach releases only the registered historical test resources')
    phases=('intent','publication','slot_intent','slot_created_unrecorded','slot','subscription','running')
    for n,phase in enumerate(phases):
        a='public.setup040_source_'+str(n);b='public.setup040_target_'+str(n)
        source.execute('SELECT splitjson.create_table($1,$2::jsonb)',[a,'[["n"]]']);source.execute('INSERT INTO '+a+" VALUES(1,'{\"n\":1,\"cold\":null}')")
        runner.prepare(source,target,a,b)
        def fail(point):
            if point==phase: raise Interrupted()
        if phase=='slot_created_unrecorded':
            result=subprocess.run([sys.executable,__file__,'--die',a,b])
            ok(result.returncode==74,'real runner death after native slot creation before journal confirmation')
            # Wait for PostgreSQL to observe socket EOF and release both live
            # session locks; a lease is deliberately not stolen while live.
            for endpoint in (source,target):
                deadline=time.monotonic()+5
                while runner.value(endpoint,"SELECT count(*) FROM pg_stat_activity WHERE pid IN (SELECT backend_pid FROM splitjson._runner_leases WHERE task LIKE $1)",['replica-%:'+ (a if endpoint is source else b)])!='0':
                    if time.monotonic()>deadline: raise AssertionError('dead runner backend did not exit')
                    time.sleep(.02)

        else:
            try: runner.start(source,target,a,b,source_conninfo,phase_hook=fail)
            except Interrupted: pass
            else: raise AssertionError('phase injection not reached '+phase)
        if phase=='slot_created_unrecorded':
            try: runner.start(source,target,a,b,source_conninfo)
            except ValueError: ok(True,'ambiguous slot creation requires explicit orphan adoption')
            else: raise AssertionError('unconfirmed slot adopted automatically')
        info=runner.start(source,target,a,b,source_conninfo,adopt_slot=phase=='slot_created_unrecorded')
        runner.wait_for(target,b,lambda s:s['synced'] and runner.equal_streams(runner.logical_rows(source,a),runner.logical_rows(target,b)),source)
        again=runner.start(source,target,a,b,source_conninfo)
        ok(info['slot']==again['slot'],'setup/re-entry retains owned resource names at '+phase)
        if phase=='publication':
            source.execute('COMMENT ON PUBLICATION '+runner.identifier(info['publication'])+" IS 'foreign marker'")
            try: runner.detach(source,target,a,b)
            except ValueError: pass
            else: raise AssertionError('foreign marked publication deleted')
            ok(runner.value(source,'SELECT count(*) FROM pg_publication WHERE pubname=$1',[info['publication']])=='1','cleanup refuses an unowned publication and leaves it in place')
            source.execute('COMMENT ON PUBLICATION '+runner.identifier(info['publication'])+' IS '+runner.literal('pg_splitjson:'+runner.record(target,b)['detail']['setup']['nonce']))
        runner.detach(source,target,a,b);runner.detach(source,target,a,b)
        ok(True,'cleanup is idempotent after '+phase)
    # A mismatch after the real fence never activates or unfences either end.
    a='public.mismatch040_source';b='public.mismatch040_target'
    source.execute('SELECT splitjson.create_table($1,$2::jsonb)',[a,'[["n"]]']);source.execute('INSERT INTO '+a+" VALUES(1,'{\"n\":1}')")
    runner.prepare(source,target,a,b);runner.start(source,target,a,b,source_conninfo)
    runner.wait_for(target,b,lambda s:s['synced'] and runner.equal_streams(runner.logical_rows(source,a),runner.logical_rows(target,b)),source)
    runner.stop(target,b)
    storage=runner.record(target,b)['detail']['target_storage']
    target.execute('UPDATE '+storage+" SET hot_1='999' WHERE id=1")
    runner.resume(target,b)
    try: runner.takeover(source,target,a,b)
    except ValueError: pass
    else: raise AssertionError('mismatched final rows accepted')
    ok(runner.value(source,'SELECT write_fenced FROM splitjson._tables WHERE view_name=$1',[a])=='t','failed exact streaming comparison retains committed source fence')
    ok(runner.value(target,'SELECT follower_mode FROM splitjson._tables WHERE view_name=$1',[b])=='t','failed comparison leaves target follower protected')
    target.execute('UPDATE '+storage+" SET hot_1='1' WHERE id=1")
    runner.resume(target,b);runner.takeover(source,target,a,b);runner.detach(source,target,a,b)
    ok(runner.value(source,'SELECT write_fenced FROM splitjson._tables WHERE view_name=$1',[a])=='t','successful cleanup also retains the source fence')
print('0.4.0 replication lifecycle recovery assertions passed.',flush=True)
