# PG SplitJSON 0.4.0 release note

**English** | [简体中文](RELEASE_NOTE.zh-CN.md) · [README](README.md) · [API reference](docs/api-reference.md)

**PostgreSQL Split JSON Storage Extension (PG SplitJSON) 0.4.0** is a source release for PostgreSQL 18.6/Linux x86_64 under [Apache License 2.0](LICENSE) (`Apache-2.0`). Install `pg_splitjson`; call APIs in `splitjson`.

## Changes

- `update_rows` applies an atomic request to 0–1000 distinct IDs, with 1–64 ordered set/increment operations per row. Locks are acquired in ID order; optional revisions are checked under the lock. Each changed row is written once. A stale token or constraint failure rolls back the whole request.
- Common hot writes transfer native PostgreSQL parameters and retain caller-aware fresh planning, ACL/RLS and write-fence checks. Exact existing hot writes continue to avoid reading or assigning cold. No retained plan/metadata cache is introduced.
- `explain_update` diagnoses hot routing without a row write lock or cold read. Opt-in backend/role counters are bounded to 128 entries, survive rollback, and are not committed audit totals.
- Structured compound B-trees support hot/business keys, collation, order, NULLS order, eligible INCLUDE columns and guarded numeric/boolean expressions. Concurrent parent/leaf plans, drift checks, manifests and restore are supported.
- JSONL export/import and final comparisons stream rows with exact JSON numbers. Import batches remain one atomic import. WAL replay spills complete source transactions to bounded private files, commits progress with target writes, then acknowledges WAL. Backend-bound leases and journalled replication setup provide explicit recovery and owned-resource cleanup.
- Corrected pgbench latency parsing and equivalent-index comparisons replace the withdrawn historical percentiles. The [benchmark report](docs/benchmark-040.md) records workload-specific WAL benefits, throughput costs and regressions; this is not a general speedup claim.

The [fixed-count memory comparison](docs/memory-benchmark-040.md) uses equal data and completed operations on both sides and reports lower hot-write PSS alongside higher nonhot/full-read memory.

## Upgrade and compatibility

Install matching library/SQL files during a quiesced maintenance window and recycle backends that loaded older code. Use `ALTER EXTENSION pg_splitjson UPDATE TO '0.4.0';`, then `SELECT splitjson.check_all(true);`. The official 0.1.0 → 0.2.0 → 0.3.0 → 0.4.0 chain is preserved. The 0.3.0 upgrade is transactional and preserves existing API OIDs/grants, business row descriptors, revision tokens and cold v1/v2 bytes. New APIs require explicit grants through `grant_access`; existing roles do not silently receive them. Cold writes still use format 2; both formats remain readable.

Snapshot format 2 accepts 0.3.0/0.4.0 manifests. Copying compound definitions requires explicit `compound_indexes` selection. Online layout migration still creates a new managed target; source constraints/defaults/ACLs and later writes are not implicitly copied. Same-layout native logical replication requires matching versions/layouts and explicit local security/DDL deployment. See the [runbook](docs/production-runbook.md) and [implementation contract](docs/release-contract-040.md) for limits and failure recovery.

## Verification and boundaries

Fresh private PG18.6 labs passed regression, formal upgrades, permissions/RLS, concurrency/MVCC, real index plans, physical indexed cold TOAST reuse, dump/restore, snapshot/WAL migration, replication recovery, crash/PITR and physical promotion. [Validation](docs/validation-040.md) identifies the runs and their evidence. Tests use `scripts/test-remote.sh`; no existing PostgreSQL instance is connected to or changed.

Only PG18.6/Linux x86_64 is validated. Native view `ON CONFLICT`, arbitrary transparent view-DML translation, non-id partition keys, cross-layout continuous logical reassembly and multi-primary replication are excluded. General duality views are permanently outside scope. Result-size rejection follows receipt of one native row and does not cap PostgreSQL's allocation for one JSON value. A lost initial snapshot requires rebootstrap; an expired live runner must disconnect/release before replacement. `pg_dump -t` on a business view does not include private storage dependencies.

The explicit source archive is `build_output/0.4.0/pg_splitjson-0.4.0.zip`, with a sibling SHA-256 file. It excludes Git data, local labs, databases, dumps, binaries, caches and JSONL exports. Historical installation SQL, evidence and versioned archives are preserved. No tag, push or GitHub upload is performed.
