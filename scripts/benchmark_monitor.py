#!/usr/bin/env python3
"""Sample CPU/RSS only in the explicitly supplied temporary lab process tree."""
import argparse
import json
import os
import signal
import time
from pathlib import Path


def main():
    p=argparse.ArgumentParser(); p.add_argument('data'); p.add_argument('output'); a=p.parse_args()
    data=Path(a.data).resolve()
    if not str(data).startswith('/tmp/pg_splitjson-lab.') or data.name!='data':
        raise SystemExit('expected private lab data directory')
    parent=int((data/'postmaster.pid').read_text().splitlines()[0])
    if os.environ.get('PGHOST')!=str(data.parent/'runtime/socket'):
        raise SystemExit('monitor connection must use this private lab socket')
    os.environ['PG_SPLITJSON_LIBPQ']=str(data.parent/'pgsql/lib/libpq.so')
    from splitjson_libpq import Connection
    db=Connection();db.execute("SET statement_timeout='1s'")
    lock_peak=0;lock_samples=0;lock_total=0;last_lock=0
    done=False
    def stop(*_):
        nonlocal done
        done=True
    signal.signal(signal.SIGTERM,stop); signal.signal(signal.SIGINT,stop)
    initial={}; observed={}; peak=0; samples=0
    while not done:
        stats={}
        for path in Path('/proc').glob('[0-9]*/stat'):
            try:
                raw=path.read_text(); tail=raw[raw.rindex(')')+2:].split()
                stats[int(path.parent.name)]=(int(tail[1]),int(tail[11])+int(tail[12]),int(tail[21])*os.sysconf('SC_PAGE_SIZE'))
            except (OSError,ValueError,IndexError): continue
        children={parent}
        for _ in range(8):
            more={pid for pid,(ppid,_,_) in stats.items() if ppid in children}
            if more<=children: break
            children|=more
        rss=0
        for pid in children:
            if pid not in stats: continue
            _,cpu,memory=stats[pid]; rss+=memory
            if samples==0: initial[pid]=cpu
            observed[pid]=cpu
        peak=max(peak,rss); samples+=1
        if time.monotonic()-last_lock>=.2:
            row=db.execute("SELECT count(*)::integer n FROM pg_stat_activity WHERE datname IN ('splitjson_benchmark','splitjson_scale_benchmark') AND wait_event_type='Lock'")[0]
            n=int(row['n']);lock_peak=max(lock_peak,n);lock_total+=n;lock_samples+=1;last_lock=time.monotonic()
        time.sleep(.02)
    db.close()
    Path(a.output).write_text(json.dumps({'lock_sample_count':lock_samples,'lock_waiters_peak':lock_peak,'lock_waiters_sample_mean':lock_total/lock_samples if lock_samples else None,'sampled_server_cpu_s':sum(v-initial.get(k,0) for k,v in observed.items())/os.sysconf('SC_CLK_TCK'),
                                         'summed_server_peak_rss_bytes':peak,'monitor_samples':samples}))


if __name__=='__main__': main()
