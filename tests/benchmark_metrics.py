#!/usr/bin/env python3
"""Known transaction durations deliberately differ from timestamp microseconds."""
import sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from benchmark_metrics import summarize

result=summarize(['0 1 10 0 1234 999999','0 2 20 0 1235 888888',
                  '0 3 30 0 1236 777777','0 4 skipped 0 1237 666666',
                  '0 5 failed 0 1238 555555'])
assert result=={'samples':3,'failed':1,'skipped':1,'p50_us':20,'p95_us':30,'p99_us':30},result
assert summarize([])['p50_us'] is None
for invalid in ('0 1 NaN 0 12 34','0 1 -1 0 12 34','0 1 2'):
    try: summarize([invalid])
    except ValueError: pass
    else: raise AssertionError(invalid)
print('PG18 benchmark parser: duration/failure/skip/invalid records passed')
