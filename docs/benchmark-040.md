# PG SplitJSON 0.4.0 corrected benchmark report

**English** | [简体中文](benchmark-040.zh-CN.md) · [Validation](validation-040.md)

The measured benefit is reduced hot-write WAL and efficient access to declared hot paths, not a general TPS increase. The 0.4.0 indexed-counter case used a median **547.5 bytes** of WAL per commit versus **18,927.1 bytes** for native JSONB in the same run, about **97.1%** less; throughput was **1,003.6 versus 3,181.7 TPS**. Several single-row update cases regressed against 0.3.0; the tables retain those results.

A separate [equal-data/equal-operation memory comparison](memory-benchmark-040.md) measures RSS/PSS/private pages with fixed completed operation counts; it is not inferred from the differing TPS runs below.

## Environment, provenance and method

- 2026-11-15, 10.10.10.131, Linux 4.18.0-553.el8_10.x86_64, PostgreSQL 18.6. Each run used a copied installation and private PGDATA/socket; no existing instance was connected to or changed. Baseline lab `YbPtQj` and candidate lab `ArB2iF` ran sequentially, without overlapping each other or other project tests. Other host load, CPU frequency and cache isolation were not controlled; this is not an exclusive-host result.
- Baseline C/SQL is the official 0.3.0 from `git archive d1b98bd59ea5ba473fc5fa63aa0662f7b3fd564f`, overlaid with the same corrected harness/libpq. Candidate implementation is `2994f5c` plus the then-current test scripts. Later CLI limits, tests and docs do not change the measured hot-write/query code. Reproducing the baseline via `scripts/benchmark-input.py` requires repository Git history.
- 200 rows, 4 clients/threads, prepared protocol, seed=42, 100% non-aggregate logs. Payload is 16,384 characters of concatenated MD5 blocks; measured core document text averages **16,482.46 bytes**, native stored values **16,518 bytes**. Both sides define equivalent state text indexes; extended cases define equivalent numeric counter indexes. Native doc uses EXTERNAL; heap fillfactor=70, partition cases have 4 HASH(id) leaves.
- Each of 12 core cases runs 3 times for 8 seconds; 2-second warmup is followed by another reset of both sides and VACUUM/ANALYZE. Extended cases run 3 times for 4 seconds with 1-second warmup, reset and checkpoint; maintenance runs once for 60 seconds per side. Core cases do not explicitly checkpoint before each measurement. Default costs remain enabled; access plans are not forced to match: native PostgreSQL may choose a sequential scan for 200 rows and 50% state selectivity.
- Latency is PG18 pgbench's third transaction/script-duration column. Baseline has 56 runs and **1,541,852** completed script iterations; candidate has 71 runs and **1,751,895**; failures/skips are all zero. Hot increments and all scale cases verify final counters against completed iterations; these are not per-transaction audits of every read/structural case. Only the final baseline logs are used; preliminary `tOHvlF` data is excluded.
- Tables show medians of three run metrics; TPS parentheses show min–max. p95/p99 are medians of per-run percentiles, not pooled percentiles. Maintenance has one run. WAL is the cluster LSN difference and includes full-page images, segment-boundary padding (archive_timeout=5s), checkpoint and background activity; nonzero read-case WAL cannot be attributed to the query itself.
- Raw logs retain the earlier `wal_per_commit` key whose denominator is actually pgbench iterations; this report consistently labels it WAL/iteration. A `mixed` iteration executes the update/API and SELECT as two implicit transactions, so WAL/SQL commit is half that figure; other cases have one transaction per iteration. The current harness emits both units separately without changing the workload.

## Core cases

`hot_same` contends on one ID; `hot_diff` picks IDs 1–200; `indexed_read` queries state; `cold_read` queries nonhot cold_key; `mixed` executes one increment and one state query; `structural` sets nonhot cold_key (repeatedly assigning the same value, a fallback-path stress case rather than a logical value change every time).

| Case | 0.3.0 TPS (range) | 0.4.0 TPS (range) | TPS change | 0.4.0 p95 / p99 ms | WAL/iteration B: 0.3 → 0.4 |
| --- | --- | --- | --- | --- | --- |
| `split_hot_same` | 763.0 (224.0–779.6) | 779.1 (742.7–806.1) | +2.1% | 14.242 / 20.488 | 2,448.7 → 3,658.0 |
| `split_hot_diff` | 998.2 (174.9–1,062.0) | 950.2 (928.1–1,031.2) | -4.8% | 11.402 / 15.288 | 2,975.5 → 2,037.0 |
| `split_indexed_read` | 32,244.9 (32,094.8–32,260.7) | 38,991.4 (38,909.1–41,216.2) | +20.9% | 0.237 / 0.371 | 43.5 → 12.0 |
| `split_cold_read` | 1,158.2 (1,114.5–1,176.9) | 1,133.6 (1,087.6–1,188.9) | -2.1% | 10.020 / 14.542 | 994.3 → 212.0 |
| `split_mixed` | 1,018.0 (918.9–1,035.8) | 949.2 (906.9–999.9) | -6.8% | 11.960 / 15.636 | 2,207.3 → 1,370.4 |
| `split_structural` | 742.4 (729.9–777.0) | 741.0 (721.2–744.9) | -0.2% | 12.756 / 16.540 | 18,762.3 → 18,762.4 |
| `native_hot_same` | 1,823.1 (1,619.7–1,894.9) | 1,812.9 (1,734.7–1,861.2) | -0.6% | 8.247 / 15.333 | 18,680.3 → 18,776.6 |
| `native_hot_diff` | 2,863.7 (2,754.4–2,938.0) | 2,612.0 (1,479.8–2,841.6) | -8.8% | 2.747 / 10.880 | 18,825.8 → 18,828.1 |
| `native_indexed_read` | 2,586.0 (2,569.3–2,630.7) | 2,601.3 (2,526.7–2,602.3) | +0.6% | 2.790 / 11.390 | 454.8 → 450.1 |
| `native_cold_read` | 2,517.9 (2,500.8–2,604.4) | 2,563.6 (2,448.9–2,606.9) | +1.8% | 2.895 / 11.422 | 92.3 → 759.8 |
| `native_mixed` | 1,212.6 (1,104.5–1,235.3) | 1,175.8 (1,171.3–1,213.2) | -3.0% | 10.466 / 14.367 | 18,667.6 → 19,050.9 |
| `native_structural` | 2,887.8 (2,772.4–3,020.0) | 2,938.9 (2,261.1–3,077.1) | +1.8% | 2.645 / 10.435 | 18,818.6 → 18,813.4 |

Median exact-state read TPS rose about 20.9%, while mixed updates regressed about 6.8%, random hot updates about 4.8%, and cold reads about 2.1%. Same-row hot writes rose about 2.1% but remained slower than native. The optimization does not remove caller-aware planning, mapping validation or lock costs. Short-run WAL varies substantially; a single low-WAL run is not a stable guarantee.

## Indexed, RLS, partition and maintenance cases

These update counter with a numeric index; `maintenance` lasts 60 seconds. Indexed WAL per changed row exceeds the ideal unindexed-hot-write lower bound; TOAST reuse is not heap HOT. Candidate RLS median TPS regressed about 15.9%. Both baseline native RLS and candidate split RLS retain a low-throughput outlier rather than selecting the fastest run.

| Case | 0.3.0 TPS (range) | 0.4.0 TPS (range) | 0.4.0 p95 / p99 ms | WAL/commit B: 0.3 → 0.4 | Sampled CPU µs/commit: 0.3 → 0.4 |
| --- | --- | --- | --- | --- | --- |
| `split_indexed` | 1,025.3 (969.8–1,031.8) | 1,003.6 (932.1–1,005.9) | 10.938 / 14.398 | 546.5 → 547.5 | 1,176.9 → 1,214.1 |
| `split_rls` | 970.2 (968.2–975.0) | 816.2 (282.8–954.9) | 11.243 / 16.089 | 1,643.3 → 2,659.7 | 1,248.7 → 1,299.2 |
| `split_partition` | 618.8 (615.2–651.7) | 650.4 (607.3–696.8) | 13.601 / 18.143 | 602.3 → 596.6 | 2,051.2 → 1,867.5 |
| `split_maintenance` | 943.5 (943.5–943.5) | 998.5 (998.5–998.5) | 11.041 / 14.327 | 3,295.7 → 3,064.5 | 1,210.9 → 1,219.9 |
| `native_indexed` | 2,957.3 (2,064.1–3,249.3) | 3,181.7 (2,716.7–3,196.5) | 2.573 / 9.988 | 18,991.4 → 18,927.1 | 226.4 → 226.3 |
| `native_rls` | 3,122.6 (735.7–3,354.1) | 3,275.1 (3,024.8–3,441.1) | 2.482 / 10.176 | 18,928.5 → 18,913.6 | 211.5 → 212.1 |
| `native_partition` | 2,953.9 (2,066.1–3,066.4) | 3,131.7 (2,844.3–3,414.0) | 2.403 / 9.997 | 18,960.9 → 18,973.4 | 226.6 → 225.1 |
| `native_maintenance` | 2,491.2 (2,491.2–2,491.2) | 2,387.1 (2,387.1–2,387.1) | 2.995 / 11.118 | 23,361.1 → 23,610.2 | 259.1 → 251.2 |

Explicit VACUUM/ANALYZE and check_table passed after the 60-second runs. Candidate maintenance logs show `n_tup_hot_upd=0` on both indexed-counter relations and observed autovacuum on both. These cumulative asynchronous statistics do not make `n_dead_tup=0` proof of no bloat or no long-term maintenance. Core cases also finish with REINDEX and check_all.

## Statistics overhead and multi-row batches

These use the same indexed relation. Both statistics settings run inside BEGIN/SET LOCAL/COMMIT; 4 clients contend on ID=1, so comparison with random-ID cases cannot isolate statistics cost. Every batch client updates the same IDs 1..N, a strongly overlapping contention workload. Row throughput is transaction TPS times batch size, not independent transaction throughput.

| Case | 0.4.0 transaction TPS (range) | Changed rows/s | p95 / p99 ms | Sampled CPU µs/changed row | WAL B/changed row |
| --- | --- | --- | --- | --- | --- |
| `split_stats_off` | 610.9 (602.3–619.7) | 610.9 | 16.553 / 23.528 | 1,443.6 | 712.3 |
| `split_stats_on` | 603.0 (565.4–621.6) | 603.0 | 17.015 / 23.849 | 1,463.0 | 729.1 |
| `split_batch_1` | 518.4 (493.8–524.6) | 518.4 | 18.690 / 26.487 | 2,098.2 | 540.8 |
| `split_batch_10` | 141.7 (135.8–144.0) | 1,417.1 | 54.003 / 69.101 | 735.3 | 473.3 |
| `split_batch_100` | 17.6 (17.6–17.6) | 1,760.3 | 383.029 / 509.161 | 560.8 | 1,264.6 |

Enabling counters reduced median TPS by about 1.3%; this sample does not establish a fixed overhead. A 100-row batch achieved about 1,760.3 rows/s versus 518.4 for a single-row batch, while p99 rose from 26.487 ms to 509.161 ms. Larger batches hold locks longer; choose sizes against the application's latency budget as well as row throughput.

## CPU, locks and RSS observation limits

The monitor includes only descendants of the explicit lab postmaster, reading /proc about every 20 ms and sampling database lock waiters about every 200 ms; it does not connect to other instances. It excludes monitor/client CPU, can miss short-lived processes and startup/exit gaps, and includes lab background work; it is not a hardware CPU profile. Monitoring and track_functions=all add overhead. RSS is the peak of summed process RSS and double-counts shared memory, so it is neither private memory nor proof of an unbounded allocation/leak. CPU below is normalized per script iteration; lock samples are observations, not wait durations.

| Case | Sampled CPU µs/iteration: 0.3 → 0.4 | 0.4 peak lock waiters | 0.4 median mean waiters | 0.4 summed peak RSS MiB |
| --- | --- | --- | --- | --- |
| `split_hot_same` | 1,277.6 → 1,265.1 | 3 | 2.237 | 350.0 |
| `split_hot_diff` | 1,151.4 → 1,218.8 | 1 | 0.027 | 372.6 |
| `split_indexed_read` | 42.4 → 33.9 | 0 | 0.000 | 341.5 |
| `split_cold_read` | 1,349.0 → 1,391.5 | 0 | 0.000 | 353.1 |
| `split_mixed` | 1,187.1 → 1,270.9 | 1 | 0.000 | 372.4 |
| `split_structural` | 1,674.4 → 1,696.3 | 2 | 0.000 | 713.0 |
| `native_hot_same` | 299.9 → 296.5 | 3 | 2.135 | 819.1 |
| `native_hot_diff` | 238.4 → 236.0 | 4 | 0.057 | 849.7 |
| `native_indexed_read` | 600.0 → 600.8 | 0 | 0.000 | 371.2 |
| `native_cold_read` | 609.4 → 599.0 | 0 | 0.000 | 358.7 |
| `native_mixed` | 938.0 → 950.7 | 4 | 0.108 | 837.7 |
| `native_structural` | 228.8 → 226.0 | 1 | 0.026 | 857.3 |

## Compound-index write cost supplement

A separate `UCga5W` probe uses 100 rows, 16 KiB cold payloads and the same 1000 hot increments in one committed transaction, repeated 3 times after reset/checkpoint. Median `pg_stat_wal.wal_bytes` per changed row is 344.492 without a query index, 435.548 with a numeric path index, and 460.298 with a text/numeric compound B-tree plus INCLUDE id. The compound case adds about 5.7% over the single-index arm under these conditions. This record-byte metric excludes segment padding but includes lab background WAL; it must not be pooled with the earlier LSN-span workload. Counts and check_table pass in every arm. Raw evidence: `index_cost_040.log`.

## Evidence and reproduction

Raw repository evidence is under `docs/validation/pg-splitjson-0.4.0/`: `baseline-030-corrected-final.log`, `baseline-030-scale.log`, `candidate-040-corrected-final.log`, `candidate-040-scale.log` and matching environment/shutdown records. Historical logs are unchanged; prior percentiles remain withdrawn under the [errata](benchmark-errata-030.md). The source archive includes this report, not raw lab logs or databases.

```sh
./scripts/test-remote.sh root@10.10.10.131 /usr/local/pgsql-18.6 benchmark-030
./scripts/test-remote.sh root@10.10.10.131 /usr/local/pgsql-18.6 benchmark
```

Run sequentially, without concurrent project experiments. These are not capacity-planning results, multi-hour endurance, all document/batch sizes, all index combinations or a production SLA. Compound-index plan/TOAST/recovery correctness and resource limits are recorded separately in [validation](validation-040.md); this benchmark makes no claim that compound indexes themselves increase update throughput.
