# PG SplitJSON 0.4.0 equal-data and equal-operation memory comparison

**English** | [简体中文](memory-benchmark-040.zh-CN.md) · [Performance](benchmark-040.md) · [Validation](validation-040.md)

With identical documents and operation counts, SplitJSON used lower instance PSS for hot writes and more for nonhot writes/full reads. For 2000-row hot increments, the median of three sampled instance-PSS peaks fell from native JSONB's **98.78 MiB** to **56.21 MiB**, about **43.1%** less. Nonhot increments rose from **98.06 MiB** to **120.08 MiB**; full reads rose from **67.32 MiB** to **70.41 MiB**. These results do not imply every memory metric falls: hot-path backend private pages increased.

## Comparison conditions

- 2026-11-15, PostgreSQL 18.6/Linux x86_64, private lab `8ccV52`, created through `scripts/test-remote.sh` on 10.10.10.131. Only this lab's PGDATA was started/stopped; no existing instance was connected to or changed.
- Each document contains the same counter, cold_n and 16 KiB MD5-block body. Total logical JSON text is **3,284,600 bytes** for 200 rows and **32,846,000 bytes** for 2000 rows; initially **16,423 bytes** per document. Both sides insert from one immutable seed and verify total text bytes in each arm. Fields/values match; physical layouts naturally differ by storage design.
- 4 clients/threads, prepared protocol, seed=42, random IDs 1..row count. Every hot/nonhot arm commits exactly **2000 operations** (500 per client); every full-read arm commits exactly **20000** (5000 per client). More reads ensure enough samples; operation counts always match within each native/split pair. Across 36 arms there are **288000** business operations. Final counter sums verify updates; reads leave documents unchanged.
- `hot_increment` updates declared counter; `cold_increment` applies the same numeric increment to nonhot cold_n; `full_read` returns complete doc by ID. Native uses jsonb_set; SplitJSON uses increment_field. Both have only the id primary key, with no additional query index. Native doc uses EXTERNAL and both heaps use fillfactor=70. This setup is separate from the indexed TPS benchmark.
- Reset the selected relation, VACUUM/ANALYZE and checkpoint before each arm; restart only this private instance, then warm the selected design with a full-document length scan before measuring. This removes the previous arm's shared-buffer residency. Both sides have the same library/SQL and load pg_splitjson; execution counters are off. Repeat each size/operation/arm 3 times, reversing native/split order in repetition 2.

## Main results

Units are MiB (1 MiB=1048576 bytes). Values are medians of sampled run peaks, with min–max peaks in parentheses, not time averages or memory caps. Instance PSS includes this lab's postmaster and descendants (background and monitor connection included) with shared pages proportionally attributed; backend PSS sums the 4 business backends.

| Rows | Operation | Operations per arm | Native instance PSS MiB (range) | SplitJSON instance PSS MiB (range) | Instance PSS change | 4-backend PSS MiB: native → SplitJSON |
| --- | --- | --- | --- | --- | --- | --- |
| 200 | `hot_increment` | 2000 | 69.98 (69.77–70.69) | 55.80 (55.79–55.92) | -20.3% | 51.41 → 35.03 |
| 200 | `cold_increment` | 2000 | 68.40 (67.48–69.69) | 90.21 (89.40–90.32) | +31.9% | 51.02 → 71.97 |
| 200 | `full_read` | 20000 | 37.42 (37.38–38.55) | 40.46 (40.45–40.57) | +8.1% | 15.47 → 18.96 |
| 2000 | `hot_increment` | 2000 | 98.78 (98.18–99.08) | 56.21 (56.12–56.29) | -43.1% | 80.73 → 35.57 |
| 2000 | `cold_increment` | 2000 | 98.06 (97.68–98.78) | 120.08 (119.71–120.35) | +22.5% | 79.48 → 102.24 |
| 2000 | `full_read` | 20000 | 67.32 (67.31–67.44) | 70.41 (70.38–70.48) | +4.6% | 45.65 → 48.95 |

## RSS, PSS and private-page detail

RSS double-counts pages mapped by multiple processes; PSS apportions shared pages. Private pages are smaps Private_Clean+Private_Dirty (often called USS), not PostgreSQL memory-context/private-heap allocations; changes in page sharing also affect this metric. Columns independently take peaks then medians, so peak columns cannot be added together.

| Rows | Operation | Arm | 4-backend RSS MiB | 4-backend PSS MiB | 4-backend private MiB | pgbench RSS MiB | Full 4-backend sample range |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 200 | `hot_increment` | native | 200.36 | 51.41 | 7.52 | 4.13 | 19–21 |
| 200 | `hot_increment` | split | 100.77 | 35.03 | 24.75 | 4.14 | 58–63 |
| 200 | `cold_increment` | native | 197.04 | 51.02 | 7.47 | 4.07 | 19–35 |
| 200 | `cold_increment` | split | 229.49 | 71.97 | 26.73 | 4.06 | 74–82 |
| 200 | `full_read` | native | 75.41 | 15.47 | 5.51 | 4.22 | 10–14 |
| 200 | `full_read` | split | 81.72 | 18.96 | 7.87 | 4.29 | 14–15 |
| 2000 | `hot_increment` | native | 261.14 | 80.73 | 19.71 | 4.10 | 20–21 |
| 2000 | `hot_increment` | split | 103.85 | 35.57 | 24.77 | 4.06 | 60–67 |
| 2000 | `cold_increment` | native | 262.72 | 79.48 | 19.82 | 4.06 | 19–23 |
| 2000 | `cold_increment` | split | 296.02 | 102.24 | 38.94 | 4.11 | 78–91 |
| 2000 | `full_read` | native | 194.75 | 45.65 | 13.22 | 4.22 | 12–12 |
| 2000 | `full_read` | split | 202.25 | 48.95 | 18.21 | 4.22 | 14–14 |

## Interpretation and limits

- Under this workload, hot writes that avoid large cold values show fewer resident/mapped shared pages, but this is not an exact attribution of every page source. SplitJSON planning, mapping and PL/pgSQL execution add private state; lower PSS does not mean every memory measure is lower.
- Nonhot writes reconstruct full JSONB and add split/validation work; full reads also restore documents. The measured increases are retained rather than selecting only the hot-path result.
- Linux /proc/PID/smaps_rollup and this lab's pg_stat_activity are sampled about every 20 ms. Backend peaks accumulate only while all 4 backends exist; a normal process-exit race skips that read. Process reads are not instantaneous/simultaneous and may miss brief peaks. Mapping, page sharing and background work influence PSS/private pages; PSS is not total memory reserved for the instance by the OS.
- Monitoring adds overhead. The client column samples only pgbench, excluding the Python controller/terminal. System page cache, cgroup peaks and long-term leaks are not measured; other host load and CPU frequency are not isolated. These are not multi-hour, varied-document-size, RLS/compound-index or all-batch capacity guarantees.

## Evidence and reproduction

Raw repository evidence is `docs/validation/pg-splitjson-0.4.0/memory-benchmark.log`, `memory-environment.log` and `memory-shutdown.log`; the source package includes this report and the test program. The first shorter-read experiment is not pooled into this report.

```sh
./scripts/test-remote.sh root@10.10.10.131 /usr/local/pgsql-18.6 memory
```

This profile repeatedly restarts only its own newly created private lab instance. Do not run concurrently with other project performance tests.
