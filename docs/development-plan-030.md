# PG SplitJSON 0.3.0 development and release plan

**English** | [简体中文](development-plan-030.zh-CN.md) · [Documentation](README.md)

**Status: implementation and PG18.6 acceptance gates complete.** PostgreSQL Split JSON Storage Extension (PG SplitJSON), `pg_splitjson` 0.3.0 is ready for a clean source package on the tested PG18.6/Linux x86_64 target. The official 0.1.0 installation script, historical evidence and 0.2.0 source archive remain frozen. The active OpenSpec change is retained as the implementation record until it is archived after review.

## Delivered scope

| Capability | Delivered behavior | Explicit boundary |
| --- | --- | --- |
| Managed RLS | Native storage policies cover business view, COPY and read/write APIs with caller-aware identity | Policy expressions use approved id/business/hot values; cold/doc, subqueries and user functions are rejected |
| Partitioned storage | id-only HASH/RANGE parent, leaf lifecycle, indexes, pruning and recovery | No subpartitions, foreign leaves, other partition keys or UNION routing views |
| Hot layout migration | Snapshot and online WAL modes, original-layout state, atomic replay, resume/abort, final fence | Source remains unchanged and traffic switch is manual |
| Same-layout logical replication | Manifest, same private storage name, native publication/subscription, status, pause/resume and takeover | PG18.6/0.3.0 same layout; no implicit DDL/ACL/policy copy, cross-layout reassembly or multi-primary |
| Dedicated upsert / Patch | Native atomic upsert, row-token conditions, RFC 6902 and RFC 7396 profiles | Business-view `ON CONFLICT` remains unsupported |
| Query and indexes | Typed guards, collation-aware B-trees, range/suffix extraction and exact-path SELECT rewrite | Unsafe/dynamic predicates retain native plans |
| Relation portability | Snapshot manifest/rows, declarative schema plan and transactional JSONL CLI | Manual dependencies and role mapping remain explicit; no arbitrary SQL |
| Recovery | pg_dump/restore, crash, PITR, physical promotion and logical takeover epoch initialization | PG18.6 same-minor/ABI physical targets only |

All experiments use [scripts/test-remote.sh](../scripts/test-remote.sh) on `10.10.10.131`; it copies `/usr/local/pgsql-18.6` into a new `/tmp/pg_splitjson-lab.*` prefix with private PGDATA/socket and auxiliary subscriber. Existing instances are never accessed. GitHub Actions, other PG18 minors and ARM are outside this validation request.

## Acceptance and release discipline

The final full lab, online migration lab and two-cluster replication lab are summarized in [validation-030](validation-030.md). The task list records each OpenSpec scenario and its evidence. `openspec validate prepare-extension-capabilities-030 --strict --no-interactive`, generated SQL checks, `git diff --check`, Python syntax checks and the explicit release-file audit must pass before packaging. The 0.2.0 archive and SHA-256 are not regenerated. No tag, push or GitHub Release is created in this work.

## Excluded behavior

PostgreSQL core changes, native hidden columns, JSONB page-level in-place updates, transparent arbitrary view DML translation, native view `ON CONFLICT`, full ORM transparency and general Oracle-style duality views are excluded. General duality views are outside this project's scope and are not a future milestone.

Dynamic wildcard physical slots (`items[*].price`), array-to-child-table mapping, independent per-element locks, UUID/composite identifiers, overlapping hot paths, limits above 64 paths/segments/business columns, arbitrary dynamic query types/joins, cross-major physical migration and cross-layout automatic logical replication are excluded. Existing missing-slot and structural-array fallback semantics remain.

## Package

`build_output/0.3.0/pg_splitjson-0.3.0.zip` and its `.sha256` file contain only the explicit source, SQL, test, script and paired public documentation set. They contain no Git data, local labs, database files, dumps, generated binaries or JSONL exports. The preserved 0.2.0 package remains available unchanged.
