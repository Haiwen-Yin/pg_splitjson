# PG SplitJSON 0.5.0 production runbook

**English** | [简体中文](production-runbook.zh-CN.md) · [Documentation](README.md)

This runbook targets PostgreSQL 18.7 on Linux x86_64 and `pg_splitjson` 0.5.0. The extension is Apache 2.0 licensed, installed as `pg_splitjson`, and exposes SQL in `splitjson`. Installation, upgrade, layout migration, replication and recovery are installer operations. Keep the extension library and SQL at the exact same version on every process that can access the database.

## Preflight and installation

1. Confirm `SELECT version()` is PostgreSQL 18.7 and record `pg_config --version`, ABI, OS, architecture and the extension library path.
2. Install the same 0.5.0 library and SQL files on the primary, physical standbys, logical subscribers and restore targets. Restart sessions that loaded an older shared library.
3. Load `pg_splitjson` before planning sessions that use automatic query rewriting (`session_preload_libraries` or `LOAD`); other APIs work through the normal extension SQL entry points.
4. Create managed relations and path indexes as the extension installer. Grant only the required business view/API privileges with `splitjson.grant_access`; never grant `splitjson_storage`, `splitjson._tables` or private functions.
5. Run `SELECT splitjson.check_all(true);`, inspect `splitjson.table_stats()`, and establish a baseline for WAL, locks, vacuum and bloat.

## Security and RLS

Use `enable_rls`, `set_policy` and `drop_policy` only through their installer APIs. Policy expressions are parsed as native PostgreSQL expressions; they may use id, business columns, declared hot values and approved identity expressions. Cold/doc access, subqueries, dynamic paths and user functions are rejected. The public C entry captures the actual caller before private metadata access, so USING/WITH CHECK, `SET ROLE`, `SESSION AUTHORIZATION`, prepared plans, security barriers and MVCC remain native PostgreSQL behavior. Test every application role, including `row_security=off`, BYPASSRLS and FORCE RLS cases.

## Upgrades, backup and recovery

Upgrade the supported catalog transactionally with `ALTER EXTENSION pg_splitjson UPDATE TO '0.5.0';`, then run `check_all(true)`. The 0.1.0 → 0.2.0 → 0.3.0 → 0.4.0 → 0.5.0 path preserves old API OIDs, public row types and raw cold values. Unknown or drifted layouts are rejected. Use whole-database `pg_dump -Fc`/`pg_restore` or physical backups; `pg_dump -t` on a business view does not include private storage dependencies. After restore, PITR, physical promotion or logical takeover, call `reinitialize_table(table,'restore'|'recovery'|'takeover')` before reopening writes. This rotates the epoch and initializes the relation sequence above retained revisions without rewriting cold data. Run `check_all(true)` and compare business-view rows before traffic resumes.

## Online layout migration

`splitjson.prepare_online_migration` creates a new follower target and an owned logical slot. Run `python3 scripts/splitjson-migrate.py start --source public.events --target public.events_v2 --paths '[["state"],["items",0]]'` with the target connection environment set through libpq. The runner keeps the exported snapshot alive through copy, applies complete source transactions, stores original-layout state for unchanged TOAST, commits target rows and progress together, and acknowledges the slot afterward. `status` reports retained bytes, slot/WAL loss, source fingerprint and fence evidence; `abort` drops only the task's slot and retains source/partial target for review. On final cutover call `complete`, which establishes an ACCESS EXCLUSIVE source write fence, replays through the final LSN, compares logical rows, rotates the target epoch and leaves the fenced source retained. The application must switch traffic explicitly; the extension never renames the source view.

## Same-layout logical replication

Use `scripts/splitjson-replication.py` with a libpq `service` or passfile reference; do not put passwords in command lines, manifests or reports. `prepare` transfers a manifest and provisions a fresh private storage relation with the same physical name/layout. `start` creates an explicitly named storage publication and subscription; business views and extension catalogs are not published. `status` reports native subscription workers, relation sync state, publisher slot/WAL retention and errors. `stop`/`resume` control the native worker. `takeover` requires a source `fence_writes` barrier, a replicated private marker, the final confirmed LSN, zero active workers, exact logical-row equality and `check_all`; it then rotates the target epoch and enables local hot APIs. The source remains retained and fenced. `detach` cleans only the registered publication, subscription, slot and marker.

RLS and ACLs are deployed explicitly at the subscriber. Native apply preserves the publisher's physical revision and skips split triggers; application roles remain subject to the subscriber's local policies. DDL, path changes, indexes, policies, credentials and roles are never implicitly replicated. Validation for 0.5.0 used PostgreSQL 18.7 on both endpoints with matching extension versions and layouts; a mixed-minor replication topology was not tested. Cross-layout automatic reassembly, multi-primary writes and publication of business views are unsupported.

## Routine operations and rollback

Dedicated hot APIs update existing hot scalar/object/array paths without reading or assigning cold. `set_fields` writes once; `increment_field` reads and calculates under one row lock. Document replacement and structural changes take the native JSONB fallback. Monitor index validity and run `VACUUM (ANALYZE)`/`REINDEX` based on observed statistics. Keep the source relation during migration/replication retention windows. Roll back by stopping traffic, restoring the last tested backup or switching to the retained source; do not downgrade extension catalogs in place.

Native view `ON CONFLICT`, arbitrary view-DML translation, non-id partition keys, cross-major physical upgrades, cross-layout logical reassembly, multi-primary operation and general Oracle-style duality views are outside this extension.

## Batch updates and bounded tools

`update_rows` makes one atomic multi-ID request, so retry the entire transaction after a retryable conflict. Requests can hold up to 1000 row locks longer than single-ID calls; choose batch sizes using measured tail latency. Use optional expected revisions to detect stale application state. A returned `updated=false` with a token means a visible no-op; a NULL token means missing/hidden. Do not treat advisory routing or nontransactional session counts as proof that a transaction committed.

Use the CLI JSONL tools for bounded exports/imports. Default result-row limit is 8 MiB (`--max-row-bytes` 1024–67108864), with one native result row necessarily serialized before size rejection. The server can still allocate a whole large JSON value. Imports use `--batch-rows` 1–128 and `--batch-bytes` 1–4194304 (defaults 128/4194304); the SQL batch limit remains 8 MiB. Maintain room for import WAL and the entire target transaction. Read the same file descriptor twice and revalidate checksums before commit; a failed import rolls back both DDL and all batches. A cancelled or lost snapshot is restarted, never resumed under a different snapshot.

Online replay decodes 4096 changes plus a complete last source transaction per peek, with 4 MiB work_mem and a 1 GiB PostgreSQL temporary-file cap. The client buffers 1 MiB before private spool and caps a source transaction at 1 GiB by default. Row/event acceptance defaults to 8 MiB. Oversize transactions, disk-full, cancellation and disconnection leave the source intact; completed source transactions may already be committed, but a partial source transaction cannot commit at the target. Restore resources and resume from committed task progress. A lost initial-copy snapshot or lost/invalidated slot requires rebootstrap. Never advance a slot manually past committed task progress.

Migration `start`, `advance` and `complete` accept `--memory-bytes` (1024–67108864; default 1048576), `--spill-bytes` (memory threshold–17179869184; default 1073741824), `--max-row-bytes` (1024–67108864; default 8388608), `--spool-dir` and `--lease-seconds` (1–3600; default 300). Use an operator-selected private spool directory with enough free space. `start --copy-batch-rows` is 1–10000 (default 1000). The PostgreSQL decoding work_mem/temp-file caps remain 4 MiB/1 GiB independently of client options. Increasing the client cap cannot bypass a server cap.

Task ownership combines a backend-bound expiring token and an exclusive advisory session lock. TTL is 300 seconds. The runner verifies ownership before writes/progress/COMMIT/acknowledgement; long individual operations can exceed TTL and require review/retry. A live expired owner retains the session lock: cancel/terminate that *registered runner backend* or wait for disconnect before replacing it. Do not steal the record or release an unrelated backend. A dead backend releases the lock; its next claim receives a fresh token. Lease state is not dumped. Native replication setup writes journalled intent before cross-database work, transactionally marks local tables/publications/subscriptions, creates the slot separately, and enables the worker only after ownership validation.

```sh
# All endpoints must be operator-selected SplitJSON databases.
python3 scripts/splitjson-replication.py recover --source-service publisher_service --source public.source --target public.replica
# Only after reviewing the registered slot name/plugin/database and crash point:
python3 scripts/splitjson-replication.py recover --source-service publisher_service --source public.source --target public.replica --adopt-slot
python3 scripts/splitjson-replication.py detach --source-service publisher_service --source public.source --target public.replica
```

`recover` reuses registered resource names. A crash between native slot creation and journal confirmation is deliberately ambiguous; normal recovery refuses it until explicit `--adopt-slot`. A recorded slot that disappeared requires rebootstrap. `detach` disables/waits for workers, unlinks the subscription's slot before dropping it, and deletes only journalled/ownership-marked resources; unexpected ownership/activity stops cleanup for review. It is idempotent after partial cleanup, retains source data and its write fence, and does not turn a partial follower into a writable table. A failed exact final comparison leaves the source fenced and the target protected. Before traffic switch, compare full ordered IDs/documents/typed values, final LSN and zero workers; hashes alone are insufficient.

For compound concurrent indexes, declare typed path guards, review each `compound_index_ddl` statement, run the commands outside an enclosing transaction and finish with registration. Partition parents are created with ONLY and attached to concurrently built leaves. Verify `check_all(true)` and actual EXPLAIN plans; default costs can prefer Bitmap + Sort. More indexes increase WAL and suppress HOT even when cold TOAST is reused. Dropping the registered index keeps type guards. Copy compound definitions through `compound_indexes` only after reviewing uniqueness/collations and target data.

## PostgreSQL 18.7 compatibility follow-up

The [PG18.7 report](compatibility-pg18.7-040.md) verifies both a new PG18.7 build and retained PG18.6 data/libraries across clean minor restart. Install both shared libraries and the control/SQL files into the actual PG18.7 prefix; changing the PostgreSQL executable alone does not provision extensions in the new prefix. An existing extension already at 0.4.0 needs no ALTER EXTENSION or layout migration solely for 18.6 → 18.7. Rebuild against the selected PG18.7 pg_config for deployment, use consistent files on all relevant nodes, and verify check_all and business behavior after the operator's maintenance restart. No existing installation or instance was changed by the compatibility tests.

## 0.5.0 batch upsert

After installing the 0.5.0 files and reconnecting sessions that loaded the old library, run the transactional upgrade and full check during a maintenance window. Run `splitjson.grant_access(...,'write')` again for application roles that need `upsert_rows`. [Upgrade instructions](../RELEASE_NOTE.md#upgrade)

Each request accepts up to 1000 distinct IDs and 16 MiB of JSONB text. The API writes in ascending ID order and returns revisions in request order. Any row error rolls back the call. If a client disconnect leaves the commit outcome unknown, verify the business state first. Replaying a committed upsert can write the row again and advance its revision. [API reference](api-reference.md#050-batch-upsert)
