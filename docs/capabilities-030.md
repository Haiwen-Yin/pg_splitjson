# PG SplitJSON 0.3.0 implementation guide

**English** | [简体中文](capabilities-030.zh-CN.md) · [Development plan](development-plan-030.md)

PG SplitJSON 0.3.0 is implemented for PostgreSQL 18.6/Linux x86_64 and is ready for the source release gate. Install `pg_splitjson`; use `splitjson` for public SQL. The implementation keeps the business view over private storage, preserves SQL NULL versus JSON null, and uses Apache 2.0. See [validation-030](validation-030.md) for the final lab evidence.

## Caller identity, RLS and writes

Public data APIs are SECURITY INVOKER C entries. They capture `GetUserId()` before private metadata access; PostgreSQL native RLS, USING/WITH CHECK, security barriers, MVCC, `SET ROLE`, `SESSION AUTHORIZATION`, prepared-plan invalidation and COPY remain in force. Installer functions compile approved policy expressions from id, business columns, declared hot values and controlled identity markers. Cold/doc, subqueries, dynamic paths and user functions are rejected. Private storage and metadata have no application ACL.

`enable_rls`, `set_policy`, `drop_policy`, `grant_access`, `row_revision`, `set_fields_if_revision`, `apply_patch`, `merge_patch` and `upsert_document` are the principal public interfaces. Revisions use `epoch:id:revision`; stale tokens return `40001`. Each physical write advances a non-cycling relation sequence outside cold. Import, recovery and takeover rotate the epoch. Exact hot updates do not read or assign cold; batches write once and numeric increments calculate under one row lock.

JSON Patch follows RFC 6901/6902 with six operations and 0–64 operations. RFC 7396 Merge Patch is also supported. Root remove, invalid pointers, array bounds, failed tests and invalid types retain native error semantics. Empty/pure-test patches do not write. View `ON CONFLICT` is intentionally unsupported; use `upsert_document`.

## Partitions, indexes and queries

`create_partitioned_table` supports only `id bigint` HASH or RANGE parents. RANGE leaves use bigint inclusive/exclusive bounds and can be created, attached and detached through controlled APIs; detached data remains available. Subpartitions, foreign leaves and other keys are rejected. Parent/leaf index planning and native partition pruning are tested.

Hot path indexes support JSONB, text with an explicit collation, numeric and boolean guards. Missing and JSON null are distinct from wrong JSON types. `find_ids`, `find_ids_range`, `get_field`, constant hot-ancestor suffix extraction and automatic exact-path SELECT rewriting honor caller permissions and MVCC. Unsafe casts, dynamic paths, role-sensitive predicates and arbitrary joins keep native PostgreSQL plans. Enable rewriting by preloading `pg_splitjson`; turning it off retains correct native results.

## Snapshot portability

`migration_plan`, `migrate_layout`, `export_manifest`, `export_rows`, `import_manifest` and `import_row` move a managed relation into a new target without mutating the source. The single-relation JSONL tool uses one REPEATABLE READ snapshot, native text output for typed business values, a SHA-256/count footer and transactional import. Full exports require complete SELECT/RLS authorization; subset exports are explicitly labeled. Defaults, NOT NULL, registered checks/indexes, collation, policies and ACLs are opt-in declarative items. Functions, sequences, foreign keys, unregistered dependencies and role creation require manual handling. No manifest SQL is executed.

## Online layout migration

`prepare_online_migration(source,target,paths,options)` registers an owned logical slot and a fenced follower target. `scripts/splitjson-migrate.py` keeps the exported snapshot alive through copy, stores original-layout states for unchanged external TOAST, validates the v1 decoder, applies complete source transactions and commits target/progress before acknowledging WAL. `migration_status` reports source fingerprint, retained bytes, slot WAL state, progress and final-fence evidence. `abort` removes only the task's slot/state. `complete` requires a native source write fence, an acknowledged final LSN and exact logical row equality; it rotates the target epoch and retains the source. Actual process and PostgreSQL crash/resume tests are included.

## Same-layout logical replication

`replication_manifest` includes PG18/extension version, storage columns, paths, cold format, partition options, layout fingerprint and publication-root rules. `prepare_replica_manifest` provisions a fresh target with the exact private storage name/layout. `scripts/splitjson-replication.py` creates a storage-only publication/subscription, reports native workers/sync/slot/WAL state, pauses/resumes and cleans only registered resources. Native apply preserves source revisions and skips split triggers; application RLS/ACL is local to the subscriber. `takeover` requires a source writer fence marker, final confirmed LSN, zero workers, exact logical rows and `check_all`, then rotates the target epoch. Same PG18.6/0.3.0 layout is required. DDL, policies, ACLs, credentials, roles, cross-layout reassembly and multi-primary writes are never implicit.

## Recovery and limits

The normal heap/WAL/TOAST path is used for pg_dump/restore, immediate crash recovery, named-point PITR, physical streaming and promotion. After recovery call `reinitialize_table(table,reason)` with `restore`, `recovery`, `import` or `takeover`, then run `check_all(true)`. Keep extension ABI/minor versions identical on physical replicas.

Supported paths are 1–64 non-overlapping paths, at most 64 segments each, including fixed nonnegative array indexes; up to 64 business columns and 64 Patch operations. Dynamic wildcard slots, arbitrary dynamic query paths, UUID/composite identifiers, non-id partition keys, cross-major physical upgrades, cross-layout automatic logical replication, native view `ON CONFLICT`, generic ORM transparency and Oracle-style duality views are outside scope. General duality views are not a future milestone.
