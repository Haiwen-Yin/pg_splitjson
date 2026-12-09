# PG SplitJSON changelog

**English** | [简体中文](CHANGELOG.zh-CN.md) · [Documentation](docs/README.md)

## 0.5.0

Source release verified on PostgreSQL 18.7/Linux x86_64.

- Add `splitjson.upsert_rows` for up to 1000 distinct IDs and 16 MiB per request, with full-request validation, ascending ID execution, input-ordered results and transaction-wide rollback.
- Reuse single-row upsert behavior for full-document conflict replacement, omitted business-column preservation, native typed values, caller privileges and RLS.
- Explicitly grant the new API through `grant_access(...,'write')`; preserve default-deny ACLs and add a transactional 0.4.0 → 0.5.0 upgrade.
- The full isolated PostgreSQL 18.7 suite passed. [Validation report](docs/validation-050.md)

## 0.4.0

Performance measurement and scale release for PostgreSQL 18.6/Linux x86_64.

- Atomic multi-ID `update_rows`, ordered row locking, conditional revisions and one write per changed row; native parameters for common hot writes with fresh caller-aware planning.
- Read-only routing explanations and default-off, role-isolated session execution counters with a 128-entry bound.
- Structured compound B-trees with guarded hot keys, business columns, INCLUDE and concurrent partition index plans.
- Exact-number streamed JSONL and cutover comparison, atomic batched import, bounded complete-transaction WAL spill, exclusive runner leases and journalled replication recovery/cleanup.
- Corrected latency parser, equivalent-index repeated 0.3.0/0.4.0 measurements and explicit throughput/WAL trade-offs; historical percentiles remain withdrawn.
- Transactional 0.3.0 → 0.4.0 upgrade, preserved old API OIDs/ACLs and cold v1/v2 bytes, explicit grants for new APIs, paired docs and remote isolated validation.
- Supplementary verification of unchanged 0.4.0 on PostgreSQL 18.7: full suite and retained-data 18.6 → 18.7 restart with old libraries; separate compatibility report, original archives/performance evidence preserved.

## 0.3.0

Production extension release for PostgreSQL 18.6.

- Row revision epochs/tokens, conditional writes, native id partition helpers, typed ranges, upsert, RFC Patch/Merge Patch profiles and snapshot portability APIs.
- Controlled native storage RLS lifecycle and same-layout replication manifests, with isolated caller/ACL and exported-snapshot/WAL technical gates.
- Optional PG18 logical decoder with explicit unchanged-TOAST, SQL NULL and JSON null states.
- Full 0.2.0 regression/recovery suite remains passing; release evidence is under `docs/validation/pg-splitjson-0.3.0/`.

## 0.2.0

Production-hardening release for PostgreSQL 18.

- Formal transactional upgrade from the official 0.1.0 catalog, with preflight rejection of unknown historical layouts.
- Least-privilege API grants, mapping drift checks, protected managed DDL, controlled rename/drop, business defaults/checks, statistics and index-maintenance helpers.
- Portable cold binary I/O, planner-registration validation and bounded C safety checks.
- Recovery and operations evidence for crash recovery, PITR, streaming replay/promotion, backup/restore, randomized differential testing and sustained workload maintenance.
- CI definitions for normal PG18, cassert and sanitizer builds, plus a clean versioned source-package generator.

## 0.2.0

The initial unpublished version is named PostgreSQL Split JSON Storage Extension, with installation identifier `pg_splitjson` and API schema `splitjson`.

- Versioned cold templates and separate hot columns, with a business view hiding the internal layout.
- Licensed under Apache License 2.0 (`Apache-2.0`).
- Single-field and batch updates, atomic numeric increments, and cold TOAST reuse for hot updates.
- Up to 64 typed business columns, with native value transfer for typmods, arrays and domains.
- Snapshot data migration from ordinary bigint/JSONB tables, preserving the source and rolling back on failure.
- Hot-path B-tree query indexes, field reads and equality ID searches, plus installer-only plan inspection.
- Whole-row view concurrency detection, role permissions, MVCC snapshots and whole-database backup/restore.
- Fully isolated PG18.6 validation of semantics, concurrency, physical TOAST reuse, index planning and WAL.
- Paired English and Simplified Chinese documentation, project introductions and API references with shared naming and examples.
- Article-informed design and workload guidance covering storage choices, hot-path selection, query/index trade-offs and physical-table monitoring.
- Native array operations and hot object/array subtree routing; typed fixed array hot slots with synchronized structural repacking.
- Cold format v2 writes with v1 reads, plus JSONB/text and typed-path index overloads.
- Automatic exact-path SELECT rewriting with planner preload, an enable switch, preserved permissions/barriers and prepared-plan invalidation.
- Array differential, concurrency, indexed cold TOAST reuse and dump/restore tests; paired current capability and validation documentation.

The early `pgjson` prototype and previous unpublished builds used the same version number. Migration requires a fresh installation and logical data transfer; no online library overwrite, in-place system catalog rename or same-version upgrade script is provided.
