# PG SplitJSON 0.4.0 validation report

**English** | [简体中文](validation-040.zh-CN.md) · [Benchmarks](benchmark-040.md) · [Implementation contract](release-contract-040.md)

0.4.0 is validated on PostgreSQL 18.6/Linux x86_64. All database work used `scripts/test-remote.sh root@10.10.10.131 /usr/local/pgsql-18.6 PROFILE`, which copied PostgreSQL into a fresh `/tmp/pg_splitjson-lab.*` prefix with private PGDATA/socket. No existing instance was connected to or changed; no local PostgreSQL server or GitHub Actions was used. The implementation branch is `feat/production-0.4.0`.

## Runs and provenance

| Gate | Lab | Result / evidence |
| --- | --- | --- |
| Final integrated full suite | `KlrZjr` | `All checks passed.`; `environment.log`, `installcheck.log`, upgrade/semantic/array/physical/planner/concurrency/portability/restore/security/WAL/recovery logs |
| Final bounded/capacity/catalog/index-cost supplements | `UCga5W` | `0.4.0 capability checks passed.`; `scale-environment.log`, `bounded_040.log`, `catalog_040.log`, `index_cost_040.log` |
| Frozen 0.3.0 corrected performance baseline | `YbPtQj` | `baseline-030-corrected-final.log`, `baseline-030-scale.log`, `baseline-030-final-environment.log` |
| Equal-data / equal-operation memory comparison | `8ccV52` | 36 arms / 288000 verified business operations; `memory-benchmark.log`, environment/shutdown logs |
| 0.4.0 corrected performance candidate | `ArB2iF` | `candidate-040-corrected-final.log`, `candidate-040-scale.log`, environment/shutdown logs |

Compact raw evidence is in the repository at `docs/validation/pg-splitjson-0.4.0/`. Earlier implementation lab `IVO8So` also passed; this report uses the later combined run and clearly identified supplements. Intermediate failed development runs are not release evidence. The 0.4.0 release package includes public reports, not raw lab logs, database files, dumps or JSONL exports.

## Correctness, permissions and physical storage

- Existing regression/semantics, 5,000-operation differential suite, array routing/fixed slots, missing versus JSON null, SQL NULL handling, business typmods/domains/arrays and stale whole-view DML checks pass on the new library/SQL.
- Multi-ID syntax/size bounds, duplicate IDs, sequential mixed replay, no-op/missing results, request order and stale revision rollback pass. Native type/unique/WITH CHECK failures roll back the full request. RLS-hidden and missing rows are indistinguishable; new APIs require both read and document-update authorization.
- Opposite-order concurrent clients complete 200 locked increments without loss; audit triggers prove one physical UPDATE per changed row. A trigger rejecting UPDATE OF cold proves exact hot batches do not assign cold. Page inspection verifies real 18-byte external pointers and every retained TOAST chunk with compound hot indexes. Two concurrent revision checks yield one winner; native external lock timeout propagates.
- Diagnostics do not write, allocate a revision or take a row write lock. MVCC tests show the snapshot's result and the later advisory route change. Role changes/revocation do not leak values or counters. A 129-role experiment proves the 128-entry LRU limit, reset snapshot and disabled tracking behavior; rollback preserves execution counts as documented.
- Real 10,000-row compound B-tree plans, multi-condition matching, ordered index-scan alternatives, prepared-plan drop/recreate invalidation and native RLS barrier fallback pass. Default costs may choose Bitmap + Sort. Parent/leaf concurrent plans, invalid uniqueness, arbitrary-SQL rejection, drift/drop, manifest opt-in and restored registration pass.

Evidence: `capabilities_040.log`, `planning_040.log`, `concurrency_040.log`, `bounded_040.log`, plus retained regression/array/security tests.

## Upgrade, backup and recovery

The official 0.1.0/0.2.0 chain and 0.3.0 → 0.4.0 transactional rollback/commit pass. Old API OIDs/signatures/grants, business descriptors, revision tokens and cold v1/v2 bytes are unchanged. Nonowner default ACLs cannot open private/new APIs; old roles receive new APIs only after an explicit grant refresh. Fresh-versus-upgraded comparison matches 235 function definitions, 85 extension column definitions, 81 constraints, 13 indexes, 3 event triggers, 12 static dump registrations and 9 new API ACLs (excluding the deliberately added test application grant and per-table dynamic objects).

Whole-database dump/restore passes legacy and new compound/RLS/API assertions. Immediate crash rolls back an uncommitted `update_rows` while preserving the committed state and compound registration. PITR and physical promotion preserve compound writes and the RLS/partition/typed-index combination; recovery/takeover rotates token epochs before reopening writes. These are supported-layout recovery checks, not cross-version physical upgrade evidence.

Evidence: `upgrade.log`, `upgrade_030.log`, `upgrade_040.log`, `catalog_040.log`, `restore.log`, `restore_040.log`, `recovery.log`.

## Bounded tools and lifecycle failures

Exact Decimal encoding and streamed comparisons preserve large JSON numerics, typed array bounds and SQL/JSON null. Corrupt checksum and a duplicate ID in a later import batch leave no target relation; all DDL/batches roll back together. Partial-read cancellation and oversize rejection drain the libpq connection for reuse.

The export supplement used 8 KiB cold strings and 200 versus 2000 rows. Output grew from 1,652,871 to 16,524,675 bytes; peak client RSS was 16,488 versus 18,020 KiB, sampled exporting-backend RSS 27,364 versus 43,588 KiB, and observed database temp-byte delta was 0 in both runs (work_mem=64 KiB, temp_file_limit=64 MiB). RSS includes shared pages and sampled backend peaks can miss short-lived allocations. This is a measured curve for these relation sizes, not a hard PostgreSQL single-value memory cap. A native serialized row must arrive before client size rejection. The separate [equal-data/equal-operation memory comparison](memory-benchmark-040.md) compares native JSONB against SplitJSON.

Online replay actually spills a source transaction, rejects a lower byte cap through the CLI, injects ENOSPC after real spill and leaves no partial target transaction. Restoring space/limits replays exactly once; repeated advance does not duplicate revisions. Earlier crash tests cover process exit before target commit, after commit before acknowledgment, real lab PostgreSQL crash, slot loss and unchanged TOAST state. Two runners cannot own one task. Expired tokens cannot renew; an expired live backend retains the exclusive lock until release/disconnect. Successful and failed operations release their own lease records.

Replication tests inject failure at every journalled setup stage, including real process death between native slot creation and confirmation. Ambiguous recovery requires explicit adoption; normal re-entry keeps resource names, mismatched ownership refuses cleanup, and detach is idempotent. Exact-compare failure preserves the source fence and target follower protection. Native initial sync, pause/resume, worker restart, partition-root replication and verified takeover pass.

Evidence: `bounded_040.log`, `online_030.log`, `online_040.log`, `replication_030.log`, `replication_040.log`, `security_gate.log`, `wal_gate.log`.

## Measurement and release boundaries

The corrected [benchmark report](benchmark-040.md) contains 127 runs, medians/ranges, p95/p99, sampled CPU/locks/RSS, WAL units, maintenance and explicit regressions. An additional three-arm test applies the same 1000 increments in one transaction, repeated 3 times: median WAL record bytes per changed row are 344.492 without a query index, 435.548 with a numeric path index, and 460.298 with a text/numeric compound index plus INCLUDE id. This uses `pg_stat_wal.wal_bytes`, excludes LSN segment padding, includes background WAL, and is a separate workload from the fixed-duration benchmark. Every arm verifies sum=1000 and check_table.

Only PG18.6/Linux x86_64 is covered. No multi-hour endurance, exhaustive workload combinations, other PG minors, ARM or universal TPS/memory claim is made. General duality views remain excluded. Upgrade and rollback procedures, live expired runners, lost initial snapshots, single-value allocation, owned-resource recovery and source fencing are documented in the [runbook](production-runbook.md). Release source/package checks and historical preservation are recorded in the repository validation README.
