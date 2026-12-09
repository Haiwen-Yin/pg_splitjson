# PG SplitJSON 0.5.0 release notes

**English** | [简体中文](RELEASE_NOTE.zh-CN.md) · [README](README.md) · [API reference](docs/api-reference.md)

PostgreSQL Split JSON Storage Extension (PG SplitJSON) 0.5.0 adds atomic batch upsert. This source release was verified on PostgreSQL 18.7/Linux x86_64 and uses Apache-2.0. [License](LICENSE)

## Batch upsert

- `splitjson.upsert_rows(regclass,jsonb)` accepts up to 1000 distinct bigint IDs and 16 MiB of serialized JSONB per request. Each item supplies a full `doc` and may supply a `business` object.
- Inserts use PostgreSQL defaults for omitted business columns. On an ID conflict, the operation replaces the document and preserves omitted business columns.
- The API processes IDs in ascending order and returns `request_no`, `id` and `revision` in input order. A permission, RLS, type or constraint error rolls back the entire call.
- Both upsert APIs use the shared per-row write path. PostgreSQL evaluates row policies under the effective caller. The batch API uses the ID as its conflict target and performs unconditional full-document writes. [API reference](docs/api-reference.md#050-batch-upsert)

## Upgrade

Install the matching 0.5.0 files with the PostgreSQL 18.7 `pg_config` during a maintenance window and reconnect sessions that loaded an older library. Then run:

```sql
BEGIN;
ALTER EXTENSION pg_splitjson UPDATE TO '0.5.0';
SELECT splitjson.check_all(true);
COMMIT;
```

The 0.4.0 → 0.5.0 test preserved existing API OIDs, logical rows, revisions, cold values and raw TOAST pointers. Grant the new API to the required application roles with `splitjson.grant_access(...,'write')`. [Production runbook](docs/production-runbook.md)

## Verification

The full isolated PostgreSQL 18.7 suite passed, including concurrency, ACL/RLS, upgrades, fresh-versus-upgraded catalog comparison, indexed cold TOAST reuse, backup and recovery, online migration and same-layout logical replication. The documented 0.4.0 performance and memory measurements describe that release's workloads. [0.5.0 validation report](docs/validation-050.md)

## Source package

Upload `pg_splitjson-0.5.0.zip` and `pg_splitjson-0.5.0.zip.sha256` as GitHub Release assets. The ZIP contains source, installation and upgrade SQL, tests and paired documentation. Use PGXS to build both extension modules. [Build instructions](README.md#build-and-validation)
