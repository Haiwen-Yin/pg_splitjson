# PG SplitJSON 0.5.0 support matrix

**English** | [简体中文](support-matrix.zh-CN.md) · [Documentation](README.md)

Version 0.5.0 was verified on PostgreSQL 18.7/Linux x86_64. [0.5.0 validation](validation-050.md) · [Historical 0.4.0 compatibility](compatibility-pg18.7-040.md)

| Area | Supported / verified | Boundary |
| --- | --- | --- |
| PostgreSQL | 18.7, PGXS build and isolated regression verified | Other major/minor versions are not claimed |
| OS / CPU | Linux x86_64, 64-bit, GCC 8.5 lab evidence | Other platforms require their own build and validation |
| Physical HA | Crash recovery, WAL archive PITR, streaming replay and standby promotion | Same PostgreSQL minor/ABI and extension files required |
| Logical backup | Whole-database `pg_dump -Fc`/`pg_restore` verified; JSONL snapshot export/import verified | View-only `pg_dump -t` omits private storage dependencies |
| JSON values | Objects, arrays, scalars, JSON null; missing differs from JSON null | SQL NULL documents/IDs rejected |
| Hot paths | Nested object paths and fixed nonnegative array indexes, up to 64 paths × 64 segments | No overlap, wildcards or arbitrary dynamic slots |
| Updates | Dedicated single, batch, delete, increment, row-token conditional write, upsert, JSON Patch and Merge Patch APIs | No JSONB page-in-place update; structural fallback repacks |
| Queries | Direct reads, equality/range helpers, JSONB/text/typed B-trees, suffix extraction and exact SELECT rewrite | Dynamic paths, unsafe casts/collations and arbitrary query forms retain native plans |
| Security | Native caller-aware storage RLS lifecycle, COPY, role grants, security barriers and private ACL checks | Policy expressions are deliberately restricted; installer owns policy DDL |
| Relations | Business views over private heap or id-only HASH/RANGE parents; typed business columns; per-leaf indexes | No other partition keys, subpartitioning or view `ON CONFLICT` |
| Online migration | Snapshot/WAL runner, unchanged-TOAST reconstruction, atomic progress, crash/resume, WAL-loss detection, final fence and abort | Application traffic switch remains explicit; source is retained/fenced |
| Logical replication | Same-layout PG18.7/0.5.0 native storage publication/subscription, worker status, pause/resume and verified takeover | No cross-layout reassembly, implicit DDL/ACL/policy copy or multi-primary |
| API integration | Dedicated API contract with production runbook and paired docs | Full ORM transparency and general Oracle-style duality views are out of scope |

All performance numbers are workload-specific evidence. Validate latency, WAL, lock waits, index cost, vacuum and bloat on the target workload.

## 0.4.0 additions

| Capability | Supported | Boundary |
| --- | --- | --- |
| Atomic multi-ID writes | 0–1000 distinct IDs, set/increment, revisions, one write per changed row | 16 MiB request, 64 operations/8 MiB per row, one relation, no insert/ID move |
| Route diagnostics | Read-only hot-only/repack/unknown, MVCC/RLS, no cold reads | Advisory; value-dependent fallback checks wait until execution |
| Session counters | Off by default, backend/role/view LRU, 128 entries | Nontransactional attempts, no shared/durable audit |
| Compound B-tree | 1–8 keys, id/business/exact hot paths, ordering/collation, INCLUDE, concurrent parent/leaves | 32 total attributes; native partition UNIQUE rule, no arbitrary SQL/partial/GIN |
| Bounded portability | Single-row libpq, exact numbers, transactional 128-row import batches | One native serialized row must fit; default row 8 MiB, SQL batch 8 MiB |
| Bounded online replay | 4096 changes plus complete transaction per peek, 1 MiB client buffer/private spill | Default source-transaction cap 1 GiB, work_mem 4 MiB, server temp cap 1 GiB |
| Lifecycle recovery | Exclusive backend leases, journalled setup, recover/detach | Live expired runner cannot be stolen; ambiguous slot requires explicit adoption |
| Exact takeover | Ordered full JSON/typed-value comparison after fence/LSN/worker stop | Same layout; failed compare retains source fence |

The [implementation contract](release-contract-040.md) is the detailed limits/permissions source. The [0.4.0 validation](validation-040.md) identifies tested evidence. More indexes and larger batches can increase WAL and tail latency; no workload-independent speedup is claimed.

## 0.5.0 batch upsert

| Capability | Supported | Boundary |
| --- | --- | --- |
| `upsert_rows` | 0–1000 distinct IDs, 16 MiB JSONB request, ID-ordered writes and input-ordered results, whole-batch rollback on permission or write errors | Bigint ID conflict target, full-document replacement, explicit write grant required |
