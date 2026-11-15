#!/usr/bin/env python3
"""Build a frozen 0.3.0 source input with the exact current benchmark harness.
Used only by test-remote.sh benchmark-030; no old source tree is modified.
"""
import io
import subprocess
import sys
import tarfile
from pathlib import Path
root=Path(__file__).resolve().parents[1]
overlays=['scripts/lab.sh','scripts/benchmark_monitor.py','scripts/benchmark_metrics.py','scripts/splitjson_libpq.py','tests/production_benchmark.sh','tests/scale_benchmark.py']
commit=subprocess.check_output(['git','-C',str(root),'rev-parse','d1b98bd^{commit}'],universal_newlines=True).strip()
archive=subprocess.check_output(['git','-C',str(root),'archive',commit])
with tarfile.open(fileobj=io.BytesIO(archive),mode='r:') as old,tarfile.open(sys.argv[1],mode='w:gz') as output:
    for item in old:
        if item.name not in overlays: output.addfile(item,old.extractfile(item) if item.isfile() else None)
    for name in overlays: output.add(root/name,arcname=name)
    marker=(commit+'\n').encode();item=tarfile.TarInfo('.baseline-commit');item.size=len(marker);output.addfile(item,io.BytesIO(marker))
print('Frozen baseline source: '+commit)
