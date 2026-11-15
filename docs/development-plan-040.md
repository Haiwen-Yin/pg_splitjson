# PG SplitJSON 0.4.0 development proposal

**English** | [简体中文](development-plan-040.zh-CN.md) · [Documentation](README.md)

**Implementation is complete; release evidence is recorded in [0.4.0 validation](validation-040.md) and the [corrected benchmark report](benchmark-040.md).** The P0/P1 scope, final signatures and resource limits are in the [implementation contract](release-contract-040.md). Work is on `feat/production-0.4.0`; the original assessment below explains the decisions, not the current availability of the APIs.

## Original assessment (before implementation)

This proposal was based on repository review at `d1b98bd`, when runtime was 0.3.0. Its future-tense wording and candidate signatures are retained as planning context. The target remains PostgreSQL 18.6/Linux x86_64, Apache 2.0, installation name `pg_splitjson` and API schema `splitjson`.

## Recommended scope

0.4.0 should reduce the cost of frequent JSON updates and make existing tools practical for larger relations. The main opportunities are execution overhead, multi-row writes, diagnostics and bounded data processing. Compound indexes are a second priority.

| Priority | Area | Repository finding | Proposed improvement | Cost / risk |
| --- | --- | --- | --- | --- |
| P0 | Benchmark correctness | The harness parses the last pgbench log column as latency, hardcodes random IDs to 1–200, and creates a state index only for SplitJSON | Correct parsing; equal query indexes; measured payload sizes; repeatable runs and TPS, latency, CPU, WAL/commit, TOAST and lock reports | Small implementation; essential before performance claims |
| P0 | Execution efficiency | Private queries convert input parameters through text and prepare/free SPI plans on each call; mapping and write guards also perform repeated catalog work | Profile first; use native parameter paths for proven hot operations; evaluate bounded, dependency-aware plan/metadata reuse | Medium–high; caller identity, RLS and write fences must stay correct |
| P0 | Multi-row writes | `set_fields` batches operations for one ID; it is not a multi-ID batch interface | One atomic request for multiple distinct IDs, deterministic lock acquisition, per-row revision checks and at most one physical update per changed row | Medium–high; RLS, errors and concurrent locks require combined tests |
| P0 | Diagnostics | `table_stats` exposes PostgreSQL relation statistics, but does not explain hot routing or fallback | Read-only route explanations plus optional session-local execution counters, explicit reasons and no document-value logging | Medium; bound overhead and prevent cross-role information leaks |
| P0 | Large data tools | JSONL export and WAL peek results are collected into client lists; replica takeover collects both complete relations; import applies one row per call | Bounded streaming/cursors, bounded import batches, spill for large source transactions, exact streaming cutover comparison, runner leases and recovery-safe lifecycle steps | High; preserve source transaction boundaries, snapshots and commit-before-ack |
| P1 | Compound indexes | Managed indexes describe one exact hot path each | Declarative multi-key B-trees over hot paths/business columns with explicit collation/order and optional INCLUDE; controlled concurrent parent/leaf plans | Medium–high; dependency checks, restore, planner behavior and write amplification |

All items above are feasible through PostgreSQL extension and client-tool interfaces. Plan-cache reuse is conditional on proving security and invalidation; if that proof fails, keep fresh planning and optimize other overhead. No speedup percentage or release date is promised before corrected measurements.

## Implementation decisions

### Establish trustworthy measurements first

Record the [0.3.0 benchmark corrections](benchmark-errata-030.md), preserving historical logs and archives. Use the transaction-duration field of the documented non-aggregate pgbench log format, count failed/skipped transactions separately, and test the parser against known records. The old `p50_us`/`p95_us`/`p99_us` fields are withdrawn as latency evidence. Report payload bytes from the database, equal native/SplitJSON indexes, actual data distribution, completed transactions, case resets, warmup, checkpoints and repetitions. Measure WAL per committed operation as well as total WAL. Include hot, cold and structural cases, RLS, partitioned storage, indexed hot fields, contention and long-running maintenance. Compare 0.3.0 and the candidate on identical conditions.

### Preserve the security and storage contract

Keep business views and private storage. Exact existing hot updates must neither read nor assign cold. A single-row batch still writes once; an increment still reads and calculates under the same row lock. Fresh caller ACL/RLS decisions and migration/follower fences must remain effective on every execution. Any reused plan must be invalidated or rebuilt after relevant role, policy, schema, index, partition, collation, layout or extension changes. Cached plans must never retain an installer capability for user expressions. Caches must have a finite size and release resources on eviction and abort.

### Define a bounded multi-row contract

The candidate entry is `splitjson.update_rows(p_table regclass, p_changes jsonb)`, returning `(request_no integer, id bigint, updated boolean, revision text)`. **This is a proposed signature, unavailable in 0.3.0.** Freeze the final signature in the specification before implementation.

The initial profile accepts 0–1000 distinct IDs in one relation and 1–64 ordered set/increment operations per ID. Inputs may include an expected revision. Reject duplicate IDs and malformed requests with `22023`; stale visible-row tokens raise `40001` and roll back the entire call. Missing and RLS-hidden rows have the same result: `updated=false`, `revision=NULL`. Returning tokens requires the same read authorization as the existing revision API. Process row locks in ID order, return results in request order, and never imply deadlock immunity against unrelated writers. Native constraint, type or WITH CHECK errors roll back the entire request. The first profile does not move IDs or create rows; use existing upsert for insertion.

### Explain updates without executing them

The candidate `splitjson.explain_update(p_table regclass, p_id bigint, p_operations jsonb)` reports whether the request is hot-only or needs a JSONB repack and why. **This is a proposed signature, unavailable in 0.3.0.** It checks the caller's permissions, uses its statement snapshot, hides excluded rows as missing, does not write or take a row write lock, and never returns hot/cold values or private relation names. It is advisory: a later write must re-evaluate under its own row lock. A diagnosis proven from declared hot paths and present hot values must not fetch cold; otherwise report unknown or an explicitly requested document inspection.

Optional session counters distinguish successful API calls, changed rows, hot routes, repacks, error outcomes and cache hits/misses. They are backend-local diagnostics, not durable audit records or transactional totals. Expose reset behavior, transaction rollback semantics and role isolation. Avoid a catalog update on every business write and avoid a mandatory shared-preload requirement.

### Bound data tools and make failure recovery explicit

Stream export rows and sorted cutover comparisons instead of loading whole relations. Preserve exact ID/document/business-value equality; a count or digest alone is insufficient to authorize takeover. Bound WAL decoding by source transactions and spill oversized transactions to private temporary files with a byte limit. Never split a source transaction into independently committed target changes. Keep progress and target writes atomic and acknowledge WAL only after commit. Bound memory by configured buffers plus the largest accepted row, with explicit oversize behavior and disk limits.

Use task ownership/leases so two runners cannot advance one job simultaneously. Make publication/subscription setup and cleanup resumable across failures between databases, with a journal of owned resources and explicit orphan recovery. Never remove an unregistered slot/publication/subscription, implicitly unfence a failed cutover source or reuse an expired exported snapshot. Initial snapshot failure may require rebootstrap; replay after a completed snapshot remains resumable. Retain the current explicit traffic switch, source retention and same-layout replication boundary.

### Extend index management conservatively

Accept structured keys referring only to declared hot slots or business columns. Reject arbitrary SQL fragments. Define native NULL, uniqueness, collation, direction and NULLS-ordering behavior; include the partition key in partitioned unique indexes when PostgreSQL requires it. INCLUDE is limited to eligible ordinary columns, because PostgreSQL does not support expression INCLUDE columns. Register dependencies and test concurrent leaf creation/parent attachment, typed guards, drift checks, restore and migration manifests. Partial predicates, hot-subtree GIN indexes and new automatic query forms remain separate candidates until their security and cost are measured.

## Additional candidates

| Candidate | Feasibility | Recommendation |
| --- | --- | --- |
| Partial indexes and controlled hot-subtree GIN | Possible through extension APIs | Evaluate after compound B-trees; account for predicate/RLS security and index WAL |
| Bounded hot-path selection advice | Possible with explicit sampling and supplied operation statistics | Build on diagnostics; never change a layout automatically |
| UUID/composite IDs and other partition keys | Possible in principle, but touches all DML, revisions, manifests and routing | Separate compatibility project after 0.4.0 |
| Native scalar hot-column types | Possible with format/type semantics work | Defer; current guarded JSONB hot columns preserve arbitrary JSON values |
| Cross-layout logical replication | Possible with a dedicated logical consumer and original-layout state | Separate from native same-layout subscription; not a 0.4.0 commitment |
| Automatic interception of ordinary view UPDATE | Some narrow forms may be possible | Research separately; do not promise general ORM transparency |

General Oracle-style duality views remain permanently outside project scope. Core JSONB page-in-place updates and native view `ON CONFLICT` are excluded; existing dedicated APIs remain the integration contract. Dynamic wildcard slots and independent array-element locks would change the storage model and are not part of this proposal. Other PG18 minors, ARM and actual GitHub Actions runs remain outside the requested validation scope.

## Workflow and acceptance

Work starts from `d1b98bd` on `feat/production-0.4.0-spec`. The [OpenSpec draft](../openspec/changes/prepare-performance-and-scale-040/proposal.md) records the scope and acceptance cases. Before implementation, reconcile and archive the completed 0.3.0 change without rewriting its historical content, then synchronize the canonical specifications. This assessment leaves that record intact.

Proposed implementation order: benchmark corrections → baseline profiling → safe execution improvements → multi-row writes → diagnostics → bounded tools and failure recovery → compound indexes → integrated release gates. Validate correctness, RLS/ACL and role invalidation, concurrent increments/conditions, real B-tree plans, raw indexed cold TOAST reuse, dump/restore, upgrade and recovery. Test large relations/transactions, runner races, memory bounds and disk-full failures. Add a transactional 0.3.0 → 0.4.0 upgrade and compare fresh versus upgraded catalogs while preserving cold v1/v2 and old API OIDs/signatures.

All database work must use `scripts/test-remote.sh` to create private PG18.6 labs on `10.10.10.131`; no existing instance or local PostgreSQL server is used. Keep runtime/control, historical installation SQL and the existing versioned archives unchanged during specification preparation. Mark implementation tasks complete only with new evidence; generate `build_output/0.4.0/` only after those gates pass. No tag, push or GitHub upload is part of this assessment.
