#!/usr/bin/env python3
"""Parse PG18 non-aggregate pgbench logs; never treat timestamps as latency."""
import argparse
import json
import math
from pathlib import Path


def summarize(lines):
    durations=[]; failures=0; skipped=0
    for line in lines:
        fields=line.split()
        if not fields: continue
        if len(fields)<6: raise ValueError('expected PG18 non-aggregate log with at least six fields')
        raw=fields[2]
        if raw=='skipped': skipped+=1; continue
        if raw=='failed': failures+=1; continue
        duration=float(raw)
        if not math.isfinite(duration) or duration<0: raise ValueError('invalid pgbench duration')
        durations.append(duration)
    durations.sort()
    def percentile(p):
        return None if not durations else durations[max(0,math.ceil(len(durations)*p)-1)]
    return {'samples':len(durations),'failed':failures,'skipped':skipped,
            'p50_us':percentile(.50),'p95_us':percentile(.95),'p99_us':percentile(.99)}


def main():
    parser=argparse.ArgumentParser(); parser.add_argument('directory'); args=parser.parse_args()
    print(json.dumps(summarize(line for path in sorted(Path(args.directory).glob('pgbench_log.*'))
                              for line in path.read_text().splitlines()),sort_keys=True))


if __name__=='__main__': main()
