# PG SplitJSON 0.3.0 benchmark corrections

**English** | [简体中文](benchmark-errata-030.zh-CN.md) · [0.4.0 proposal](development-plan-040.md)

Repository review at `d1b98bd` found problems in the historical benchmark harness and its documentation. These corrections do not represent a new run. Historical logs, OpenSpec records and release archives remain unchanged.

## Findings

| Finding | Source | Consequence |
| --- | --- | --- |
| Percentiles read `fields[-1]` | `tests/production_benchmark.sh:125` | With the non-aggregate pgbench options used here, this is the timestamp's microsecond component, not transaction duration. Historical `p50_us`, `p95_us` and `p99_us` are invalid as latency measurements. Use the documented third field for duration and validate record format. |
| Payload description says about 256 KiB | `tests/production_benchmark.sh:51`, `docs/validation.md:31` | `repeat(md5(g::text),512)` generates 16,384 payload characters, about 16 KiB before JSON framing. Report measured logical/stored sizes; do not infer a 256 KiB workload. |
| Query indexes are asymmetric | `tests/production_benchmark.sh:54` | Only SplitJSON receives a state-expression B-tree. These indexed-read cases do not establish a fair equivalent-index comparison. |
| Random IDs ignore configurable scale | `tests/production_benchmark.sh:66` and other case files | Workload distribution stays at IDs 1–200 even when scale changes. A smaller scale can produce missing-row operations. |
| Published example does not match final compact log | `docs/validation-030.md:16`, `docs/validation/pg-splitjson-0.3.0-final/full.log` | The final compact log reports `split_cold_read` TPS `1201.707333`, not the example's `532.744291`. Cite the identified run directly. Neither result is a corrected 0.4.0 measurement. |

## Interpretation and next measurements

TPS and WAL counters in raw logs remain observations of those historical runs. These parsing and setup findings do not by themselves invalidate the separate correctness, recovery or raw TOAST-pointer/chunk assertions. They do require withdrawing the old latency percentiles, correcting payload descriptions, identifying run provenance, and avoiding equivalent-index or general speedup claims. In particular, the final compact run reports lower TPS for SplitJSON than native JSONB in the hot-only cases, alongside reduced WAL; reduced WAL alone does not establish higher throughput.

0.4.0 should repeat measurements after fixing the parser and workload design. Use equal indexes, identical/reset data, scale-aware IDs, measured payloads, warmup and repeated runs; report TPS, latency, CPU, WAL per committed operation, locks, failed transactions, physical TOAST reuse and maintenance behavior. Compare 0.3.0 and the candidate under the same corrected harness. Do not silently reinterpret or replace historical raw evidence.
