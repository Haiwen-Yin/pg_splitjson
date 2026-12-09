# PG SplitJSON 0.5.0 Development Plan

[English](development-plan-050.md) | [简体中文](development-plan-050.zh-CN.md) · [Documentation index](README.md)

This development plan records the batch upsert work and acceptance checks from 0.4.0 to 0.5.0.

## Current status

`upsert_rows` is implemented. Targeted API, concurrency, security and upgrade checks and the full isolated PostgreSQL 18.7 suite pass. It accepts up to 1000 distinct IDs and a 16 MiB request, executes in ascending ID order, returns input order and commits atomically. Upgrade checks preserve 0.4.0 API OIDs, revisions, cold data and external TOAST pointers. [Release notes](../RELEASE_NOTE.md)

## Scope

Version 0.3.0 provides single-row `upsert_document`; the 0.4.0 `update_rows` API does not create missing rows. Version 0.5.0 adds `upsert_rows`, allowing an application to submit multiple inserts or replacements in one SQL call with whole-batch atomicity.

API signature:

```sql
splitjson.upsert_rows(p_table regclass,p_rows jsonb)
RETURNS TABLE(request_no integer,id bigint,revision text)
```

The request contains 0–1000 distinct IDs and no more than 16 MiB of serialized JSONB text. Every item contains an integer `id` and a non-SQL-NULL full `doc`, with an optional `business` object. Inserts use PostgreSQL column defaults for omitted business columns. An ID conflict replaces the complete document and updates only explicitly supplied business columns. Rows execute in ascending ID order and results follow input order.

All rows share one SQL transaction. A permission, RLS, type or constraint failure rolls back previously processed rows. Duplicate IDs are rejected before writing. Only `id` arbitrates conflicts; other unique constraints follow PostgreSQL behavior. The API retains existing unconditional upsert semantics and is not an idempotent replay protocol.

`grant_access(...,'write')` explicitly grants the new entry point. Default ACLs do not grant it to PUBLIC or existing roles after upgrade. Native `INSERT ... ON CONFLICT` on business views, arbitrary conflict expressions, `DO NOTHING`, continuous cross-layout logical replication and general duality views are outside this proposal.

Online hot-path changes already use the existing online migration flow to build a new layout, replay WAL and perform explicit cutover. Version 0.5.0 does not duplicate that capability.

## Acceptance

- Validate empty requests, row/byte limits, malformed items, duplicate/out-of-range IDs, SQL NULL and JSON null.
- Validate defaults, preservation of omitted business columns on conflict, native types and non-ID unique constraints.
- Verify a failing row rolls back the full batch, including revisions.
- Verify ID-sorted execution and input-ordered results, concurrent conflicts, and lock behavior when mixed with other write APIs.
- Verify caller privileges, RLS INSERT/UPDATE policies, follower/write fences and least-privilege grants.
- Verify official 0.4.0 → 0.5.0 upgrade against a fresh install, atomic upgrade rollback, and unchanged old API OIDs, ACLs, data and cold/TOAST values.
- Run database tests on the authorized remote host using `scripts/test-remote.sh` with a fresh private PostgreSQL 18.7 installation, PGDATA and socket. Never operate on an existing instance.
- Keep paired English/Chinese API, SQL, limits and SQLSTATEs aligned, and audit a clean source package. This proposal does not authorize a tag, push or GitHub upload.

The OpenSpec change is archived under `openspec/changes/archive/2026-12-09-prepare-batch-upsert-050/`.
