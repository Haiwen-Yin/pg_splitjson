#!/usr/bin/env python3
"""Spilled source transactions, resource exhaustion and lease fencing."""
import errno
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from splitjson_libpq import Connection,DatabaseError
from splitjson_runner import TransactionSpool,RunnerLease
spec=importlib.util.spec_from_file_location('online040',Path(__file__).resolve().parents[1]/'scripts/splitjson-migrate.py');runner=importlib.util.module_from_spec(spec);spec.loader.exec_module(runner)

def ok(v,label):
    if not v: raise AssertionError(label)
    print('PASS:',label,flush=True)
def value(db,sql,params=()): return next(iter(db.execute(sql,params)[0].values()))
def rows(db,table): return db.execute('SELECT id,doc::text FROM '+table+' ORDER BY id')

with Connection() as db,Connection() as writer,tempfile.TemporaryDirectory(prefix='pg_splitjson-online040.') as directory:
    db.execute('CREATE EXTENSION IF NOT EXISTS pg_splitjson')
    db.execute("SELECT splitjson.create_table('public.spill_source','[[\"n\"]]')")
    db.execute("INSERT INTO spill_source SELECT i,jsonb_build_object('n',0,'body',repeat('cold',4096)) FROM generate_series(1,80)i")
    job=int(value(db,"SELECT splitjson.prepare_online_migration('spill_source','public.spill_target','[[\"n\"],[\"new\"]]')"))
    task=runner.Migration(db,job,memory_bytes=1024,spill_bytes=1024*1024,spool_dir=directory)
    task.copy(batch_size=7);task.advance()
    source_boundary=value(writer,'SELECT pg_current_wal_lsn()::text')
    writer.execute('BEGIN')
    writer.execute("SELECT splitjson.increment_field('spill_source',i,ARRAY['n']) FROM generate_series(1,80)i")
    writer.execute('COMMIT')
    unchanged=rows(db,'spill_target')
    progress=value(db,'SELECT confirmed_lsn::text FROM splitjson._jobs WHERE id=$1::bigint',[job])
    cli=[sys.executable,str(Path(runner.__file__)),'advance','--job',str(job),'--memory-bytes','1024','--spill-bytes','2048','--spool-dir',directory,'--lease-seconds','300']
    bounded=subprocess.run(cli,stdout=subprocess.PIPE,stderr=subprocess.PIPE,universal_newlines=True)
    ok(bounded.returncode==1 and 'requires review' in bounded.stderr,'CLI resource limits reject an oversize source transaction')
    invalid=subprocess.run(cli+['--lease-seconds','0'],stdout=subprocess.PIPE,stderr=subprocess.PIPE,universal_newlines=True)
    ok(invalid.returncode==2 and 'lease-seconds' in invalid.stderr,'invalid CLI limits fail before database work')
    ok(rows(db,'spill_target')==unchanged and value(db,'SELECT confirmed_lsn<=$2::pg_lsn FROM splitjson._jobs WHERE id=$1::bigint',[job,source_boundary])=='t','transaction spill limit preserves whole target transaction and committed progress')
    ok(not list(Path(directory).iterdir()),'overflow cleans only the private spill file')
    class FullDisk(TransactionSpool):
        def append(self,raw):
            super().append(raw)
            if self.spilled: raise OSError(errno.ENOSPC,'injected full private spill disk')
    original=runner.TransactionSpool;runner.TransactionSpool=FullDisk
    try:
        try: task.advance()
        except OSError as error: ok(error.errno==errno.ENOSPC,'real private spill path propagates an injected ENOSPC')
        else: raise AssertionError('disk-full injection ignored')
    finally: runner.TransactionSpool=original
    ok(rows(db,'spill_target')==unchanged,'disk-full replay commits no part of the source transaction')
    result=task.advance()
    ok(result['spilled_transactions']>=1 and result['peak_transaction_bytes']>1024,'large committed source transaction is actually spilled and reported')
    ok(rows(db,'spill_source')==rows(db,'spill_target'),'all changes are replayed exactly after recovering space/limit')
    rev=value(db,"SELECT splitjson.row_revision('spill_target',1)");task.advance()
    ok(value(db,"SELECT splitjson.row_revision('spill_target',1)")==rev,'repeated bounded advance does not duplicate a committed row update')
    with RunnerLease(db,'migration:'+str(job)):
        with Connection() as competitor:
            try: runner.Migration(competitor,job).advance()
            except DatabaseError as error: ok(error.state=='55006','two migration runners cannot advance one slot/task')
            else: raise AssertionError('competing runner succeeded')
    # More than one decoding page with unrelated committed transactions: native
    # row limit is a complete-transaction boundary, never a partial transaction.
    for _ in range(8): writer.execute("SELECT splitjson.increment_field('spill_source',1,ARRAY['n'])")
    task.advance();ok(rows(db,'spill_source')==rows(db,'spill_target'),'repeated source transactions replay without retaining a client-wide event list')
    completed=task.complete()
    ok(completed['rows_equal'] and completed['source_fenced'],'ordered native cursor cutover compares exact documents and keeps source fenced')
    ok(value(db,'SELECT count(*) FROM splitjson._runner_leases')=='0','successful/failed operations leave no active lease records')
print('0.4.0 spilled WAL/recovery/runner assertions passed.',flush=True)
