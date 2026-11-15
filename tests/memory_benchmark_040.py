#!/usr/bin/env python3
"""Fixed-count, equal-data native JSONB/SplitJSON memory comparison in one lab.

Only the lab.sh-owned PGDATA is restarted. PSS/private memory comes from Linux
smaps_rollup; RSS is also retained, with its shared-page double-counting caveat.
"""
import json
import os
import re
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from splitjson_libpq import Connection

lab=Path(os.environ['PG_SPLITJSON_LAB_ROOT']).resolve()
data=Path(os.environ['PG_SPLITJSON_LAB_DATA']).resolve()
pgbin=Path(os.environ['PG_SPLITJSON_LAB_BIN']).resolve()
if (not re.fullmatch(r'/tmp/pg_splitjson-lab\.[a-zA-Z0-9]+',str(lab)) or data!=lab/'data'
    or pgbin!=lab/'pgsql/bin' or os.environ.get('PGHOST')!=str(lab/'runtime/socket') or os.environ.get('PGPORT')!='65418'):
    raise SystemExit('memory benchmark requires the explicitly owned private lab')

def value(db,sql):return next(iter(db.execute(sql)[0].values()))

def memory(pid):
    try:
        fields={line.split(':',1)[0]:int(line.split()[1]) for line in Path('/proc/'+str(pid)+'/smaps_rollup').read_text().splitlines() if ':' in line and line.split()[1].isdigit()}
        return {'rss':fields['Rss'],'pss':fields['Pss'],'private':fields.get('Private_Clean',0)+fields.get('Private_Dirty',0)}
    except (FileNotFoundError,ProcessLookupError):return None

def tree(pid):
    found={pid};pending=[pid]
    while pending:
        parent=pending.pop()
        try:children=[int(x) for x in Path('/proc/'+str(parent)+'/task/'+str(parent)+'/children').read_text().split()]
        except (FileNotFoundError,ProcessLookupError):continue
        for child in children:
            if child not in found:found.add(child);pending.append(child)
    return found

def total(pids):
    result=dict.fromkeys(('rss','pss','private'),0)
    for pid in pids:
        metrics=memory(pid)
        if metrics:
            for k in result:result[k]+=metrics[k]
    return result

def restart():
    subprocess.run([str(pgbin/'pg_ctl'),'-D',str(data),'-m','fast','-t','30','-w','stop'],check=True,stdout=subprocess.DEVNULL)
    subprocess.run([str(pgbin/'pg_ctl'),'-D',str(data),'-l',str(lab/'runtime/memory-server.log'),'-o',
                    '-k '+str(lab/'runtime/socket')+" -p 65418 -c listen_addresses='' -c session_preload_libraries=pg_splitjson",'-w','start'],check=True,stdout=subprocess.DEVNULL)

class Monitor:
    def __init__(self,application):
        self.db=Connection();self.db.execute("SET stats_fetch_consistency=none")
        self.application=application;self.stop=threading.Event();self.error=None;self.samples=0;self.backend_samples=0
        self.postmaster=int((data/'postmaster.pid').read_text().splitlines()[0]);self.backend_peak=dict.fromkeys(('rss','pss','private'),0)
        self.cluster_peak=dict.fromkeys(('rss','pss','private'),0);self.client_peak=dict.fromkeys(('rss','pss','private'),0);self.backend_count=0
        self.baseline=total(tree(self.postmaster));self.client=None
    def run(self):
        try:
            while not self.stop.is_set():
                pids=[int(r['pid']) for r in self.db.execute('SELECT pid FROM pg_stat_activity WHERE application_name=$1',[self.application])]
                self.backend_count=max(self.backend_count,len(pids))
                backend=total(pids) if len(pids)==4 else dict.fromkeys(('rss','pss','private'),0)
                # Do not compare a partial pool or attribute shared pages to
                # the last remaining backend while its peers are exiting.
                if not all(Path('/proc/'+str(pid)).exists() for pid in pids):backend=dict.fromkeys(('rss','pss','private'),0)
                if backend['pss']>0:self.backend_samples+=1
                for peak,current in ((self.backend_peak,backend),(self.cluster_peak,total(tree(self.postmaster))),(self.client_peak,total([self.client]) if self.client else dict.fromkeys(('rss','pss','private'),0))):
                    for k in peak:peak[k]=max(peak[k],current[k])
                self.samples+=1;self.stop.wait(.02)
        except BaseException as error:self.error=error
    def close(self):
        self.db.close()
        if self.error:raise self.error
        if not self.backend_samples or self.backend_count!=4:raise AssertionError('all four pgbench backends must be sampled')

with Connection() as db:db.execute('CREATE DATABASE memory040')
os.environ['PGDATABASE']='memory040'
with Connection() as db:
    db.execute('CREATE EXTENSION pg_splitjson')
    db.execute('CREATE TABLE memory_seed(id bigint,doc jsonb)')
    db.execute("SELECT splitjson.create_table('public.memory_split','[[\"counter\"]]')")
    db.execute('CREATE TABLE memory_native(id bigint PRIMARY KEY,doc jsonb NOT NULL) WITH(fillfactor=70);ALTER TABLE memory_native ALTER COLUMN doc SET STORAGE EXTERNAL')

with tempfile.TemporaryDirectory(prefix='pg_splitjson-memory040.') as work:
    for count in (200,2000):
        with Connection() as db:
            db.execute('TRUNCATE memory_seed')
            db.execute("INSERT INTO memory_seed SELECT i,jsonb_build_object('counter',0,'cold_n',0,'body',(SELECT string_agg(md5(i::text||':'||b::text),'') FROM generate_series(1,512)b)) FROM generate_series(1,$1::integer)i",[count])
            logical=value(db,'SELECT sum(octet_length(doc::text)) FROM memory_seed')
        for operation in ('hot_increment','cold_increment','full_read'):
            iterations=5000 if operation=='full_read' else 500
            operations=4*iterations
            for rep in range(1,4):
                # Alternate order, retaining every run. Restart before each arm
                # to discard the other arm's shared-buffer residency.
                for arm in (('split','native') if rep%2 else ('native','split')):
                    restart();table='memory_'+arm
                    with Connection() as db:
                        storage=value(db,"SELECT storage_name FROM splitjson._tables WHERE view_name='public.memory_split'") if arm=='split' else 'public.memory_native'
                        db.execute('TRUNCATE '+storage)
                        db.execute('INSERT INTO '+table+' SELECT * FROM memory_seed')
                        db.execute('VACUUM(ANALYZE) '+storage);db.execute('CHECKPOINT')
                    # Reset/setup touched seed buffers; restart again before a
                    # common complete-document warmup of the selected arm.
                    restart()
                    with Connection() as db:
                        if int(value(db,'SELECT sum(octet_length(doc::text)) FROM '+table))!=int(logical):raise AssertionError('native/split logical data size differs')
                    path='counter' if operation=='hot_increment' else 'cold_n'
                    if operation=='full_read':statement='SELECT doc FROM '+table+' WHERE id=:id;'
                    elif arm=='split':statement="SELECT splitjson.increment_field('memory_split',:id,ARRAY['"+path+"']);"
                    else:statement="UPDATE memory_native SET doc=jsonb_set(doc,'{"+path+"}',to_jsonb((doc->>'"+path+"')::numeric+1),false) WHERE id=:id;"
                    script=Path(work)/'work.sql';script.write_text('\\set id random(1,:scale)\n'+statement+'\n')
                    application='memory040_'+str(count)+'_'+operation+'_'+arm+'_'+str(rep)
                    monitor=Monitor(application);thread=threading.Thread(target=monitor.run);thread.start()
                    try:
                        env=os.environ.copy();env['PGAPPNAME']=application
                        process=subprocess.Popen([str(pgbin/'pgbench'),'-n','-M','prepared','--random-seed=42','-D','scale='+str(count),'-c','4','-j','4','-t',str(iterations),'-f',str(script)],env=env,stdout=subprocess.PIPE,stderr=subprocess.PIPE,universal_newlines=True)
                        monitor.client=process.pid;stdout,stderr=process.communicate(timeout=120)
                        if process.returncode or not re.search(r'number of transactions actually processed: '+str(operations)+r'(?:/'+str(operations)+r')?(?:\s|$)',stdout):raise AssertionError('fixed-count workload failed: '+stdout+stderr)
                    finally:monitor.stop.set();thread.join();monitor.close()
                    with Connection() as db:
                        actual=int(value(db,"SELECT sum((doc->>'counter')::numeric+(doc->>'cold_n')::numeric) FROM "+table))
                        if actual!=(0 if operation=='full_read' else operations):raise AssertionError('final increment sum differs from the exact committed operation count')
                        if arm=='split':db.execute("SELECT splitjson.check_table('memory_split',true)")
                    print(json.dumps({'arm':arm,'operation':operation,'rows':count,'logical_doc_bytes':int(logical),'clients':4,'committed_operations':operations,'repetition':rep,'backend_count_observed':monitor.backend_count,'samples':monitor.samples,'four_backend_samples':monitor.backend_samples,
                        'backend_peak_kib':monitor.backend_peak,'cluster_peak_kib':monitor.cluster_peak,'cluster_baseline_kib':monitor.baseline,'client_peak_kib':monitor.client_peak},sort_keys=True),flush=True)
print('Equal-data/equal-operation memory comparison passed (36 arms; 288000 committed operations).',flush=True)
