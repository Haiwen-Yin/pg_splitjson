# PG SplitJSON 0.5.0 release validation

[English](validation-050.md) | [简体中文](validation-050.zh-CN.md) · [Documentation](README.md)

This report records implementation validation for the 0.5.0 multi-row upsert API. The target is PostgreSQL 18.7/Linux x86_64. All database work used `scripts/test-remote.sh` with fresh private installations, PGDATA directories and sockets under `/tmp/pg_splitjson-lab.*` on the authorized host.

## Results

- PG18.7 PGXS build, generated SQL checks and the existing `installcheck` regression pass.
- The full isolated suite passed, including semantic and array/query rewrite tests, RLS and planner checks, concurrency, physical TOAST reuse, backup/restore, crash/PITR, online migration and same-layout logical replication.
- `upsert_rows` boundary tests passed for empty batches, rejection above 1000 rows or 16 MiB, NULL and JSON null, malformed items, duplicate and out-of-range IDs, unknown business columns, and typed values.
- Insert defaults and conflict behavior passed. Full documents are replaced on id conflict, explicitly supplied business columns are updated, omitted business columns are preserved, and non-id uniqueness errors retain their native SQLSTATE.
- A later row error rolls back earlier document/business writes and revisions. Four concurrent clients using opposite request orders completed; results remained in input order and each id retained one row.
- ACL, missing column grants, RLS insert/update policies, hidden conflicts, write fences and id-only HASH partition routing passed.
- Transactional 0.4.0 → 0.5.0 rollback and commit passed. The check compared old API OIDs/signatures, business data/descriptors, revisions, cold bytes and raw external TOAST pointers. New API access remains denied until explicit `grant_access(...,'write')`.
- Fresh-install and upgraded catalogs match across 238 function definitions, 85 extension columns, 81 constraints, 13 indexes, 3 event triggers, 12 dump registrations and 10 new-API ACL definitions.

## Evidence

Small retained outputs are under `docs/validation/pg-splitjson-0.5.0/`. Full database dumps and local lab directories are excluded. The 0.4.0 package remains unchanged. No existing PostgreSQL instance was used or altered.

The allowlisted source package includes this report. The release notes list the upgrade steps and asset names. [Release notes](../RELEASE_NOTE.md)
