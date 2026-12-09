# PostgreSQL Split JSON Storage Extension

**PG SplitJSON · `pg_splitjson` · 0.5.0**

**English** | [简体中文](README.zh-CN.md) · [Documentation](docs/README.md) · [Project introduction](docs/introduction.md) · [API reference](docs/api-reference.md) · [Release note](RELEASE_NOTE.md)

Licensed under the [Apache License 2.0](LICENSE) (`Apache-2.0`).

A PostgreSQL 18 extension for frequent JSON field updates. Declared hot paths are stored in separate ordinary columns; the remaining content is stored in a TOASTable `splitjson.cold` template. Applications read and write a view containing `id`, `doc` and optional business columns. **Dedicated APIs update existing hot fields and object/array subtrees without reading or rewriting the cold template. Version 0.4.0 also supports fixed array hot paths and automatic SELECT query rewriting.**

Version 0.5.0 adds atomic batch upsert for inserting and replacing documents by ID. The full suite passed on PostgreSQL 18.7/Linux x86_64. [Validation report](docs/validation-050.md)

[PG18.7 compatibility verification](docs/compatibility-pg18.7-040.md) also covers a retained-data 18.6 → 18.7 restart. The new PG18.7 installation must contain the extension libraries/control/SQL; this verification leaves existing server installations unchanged.

Equal-data/fixed-operation [memory measurements](docs/memory-benchmark-040.md) compare native JSONB and SplitJSON across hot updates, cold updates and full reads.

The installation name is `pg_splitjson`; SQL APIs use `splitjson.*`. PostgreSQL reserves the `pg_` schema prefix, so the public and private schemas are `splitjson` and `splitjson_storage`.

## Design background

Yin Haiwen's article [“JSON改一个字段，凭什么要重写整篇？”](https://blog.csdn.net/yhw1809/article/details/164757146) describes stock, prices, order state and other frequent updates whose small logical changes can generate substantial physical work. Its suggestion to extract frequently updated fields into ordinary columns informs the extension's hot/cold layout. JSON remains the business interface while the update unit becomes a separate column.

Choose paths using update frequency, field presence, value size and read patterns. Reusing cold TOAST reduces one part of the cost; row versions, locking, index maintenance and vacuum remain. See the [design and workload guide](docs/design-rationale.md) for storage-model comparisons, application scenarios, a product example and operational metrics.

## Quick start

Run as the extension installer in a test database where the extension files have been installed:

```sql
CREATE EXTENSION pg_splitjson;

-- Declare storage paths using key arrays to avoid ambiguity in dotted names.
SELECT splitjson.create_table('public.events',
    '[["stats","count"],["state"]]'::jsonb);

INSERT INTO public.events VALUES
    (1, '{"stats":{"count":1},"state":"new","payload":{"large":"cold"}}'),
    (2, '{"payload":"no hot fields"}');

-- An existing exact hot field: update only its separate column.
SELECT splitjson.set_field('public.events', 1,
    ARRAY['stats','count'], '2'::jsonb);

-- An atomic batch of existing exact hot fields produces one UPDATE.
SELECT splitjson.set_fields('public.events', 1,
    '[{"path":["stats","count"],"value":3},{"path":["state"],"value":"ready"}]');

-- Calculate under the row lock to avoid lost counter increments.
SELECT splitjson.increment_field('public.events', 1, ARRAY['stats','count'], 0.5);

-- A cold field: restore, apply native jsonb_set, and repack all hot fields.
SELECT splitjson.set_field('public.events', 1,
    ARRAY['payload','large'], '"changed"'::jsonb);

SELECT * FROM public.events; -- Only id and the complete doc.

-- Creating a missing field falls back; subsequent writes can use the fast path.
SELECT splitjson.set_field('public.events', 2, ARRAY['state'], 'null'::jsonb);
SELECT splitjson.set_field('public.events', 2, ARRAY['state'], '"ready"'::jsonb);
SELECT splitjson.delete_field('public.events', 2, ARRAY['state']);

-- Ordinary SQL DML is supported; whole-document updates repack the document.
UPDATE public.events SET doc = jsonb_set(doc, '{state}', '"done"') WHERE id = 1;
DELETE FROM public.events WHERE id = 2;
```

## Update semantics

| Operation | Path or condition | Behavior |
| --- | --- | --- |
| `set_field` | Existing exact hot path | Row lock; update only hot_N; reuse the cold TOAST pointer |
| `set_field` | Hot field was missing | Apply native JSONB update and repack |
| `set_field` | Existing hot object/array descendant | Update only the hot subtree |
| `set_field` | Cold path or hot-path ancestor | Restore, update, and synchronize all separate columns |
| `delete_field` | Existing hot object/array descendant | Update only the hot subtree |
| `delete_field` | Whole hot slot or structure outside a hot subtree | Native deletion and repack all slots |
| `set_fields` | All operations within existing hot paths/subtrees | Interpret in order; merge into one UPDATE; reuse cold |
| `set_fields` | Mixed hot/cold, new fields or structural changes | Restore once, apply in order, and repack in one write |
| `increment_field` | Existing JSON number | Exact numeric addition under the row lock; hot path reuses cold |
| `UPDATE view SET doc=...` | Logical document changed | Repack the document |
| `UPDATE view SET business_column=...` | doc unchanged | Update ordinary columns; reuse cold |
| INSERT | All declared paths missing | Preserve the original JSONB template payload without adding fields |

The optional fifth `set_field` argument, `create_missing`, defaults to `true`. It follows PostgreSQL `jsonb_set`: missing intermediate objects are not created. Boolean update results indicate whether the row was found, not whether its value changed or the fast path was used.

`set_fields` accepts 1–64 operations containing exactly `path` and `value`, applied in array order. The last value wins for repeated paths; ancestor/descendant operations are evaluated in order. Any error rolls back the entire batch. Its fourth argument, `create_missing`, defaults to true; the result indicates row existence.

The fourth `increment_field` argument is a finite numeric delta, defaulting to 1. Negative and fractional deltas are supported, and the new numeric value is returned. A missing row returns SQL NULL. A missing field, JSON null, a nonnumeric target or a NaN/Infinity delta raises `22023`; counters are not implicitly created.

`id` and the business document cannot be SQL NULL. Documents may be JSON null, scalars, arrays or objects. SQL NULL in a hot column means missing; `'null'::jsonb` means a present JSON null. Business APIs reject SQL NULL arguments. Hot values may be scalars, objects, arrays or JSON null. Declare 1–64 nonoverlapping paths, each at most 64 levels deep. Keys may contain dots, quotes, digits or empty strings. Declared strings address object keys; nonnegative integers address fixed array indexes: `["items",0,"price"]` differs from `["items","0","price"]`. Operation `text[]` paths follow native object/array semantics, including negative indexes. Missing slots, parent replacement and position shifts outside a hot subtree repack all slots. A declared container-type mismatch means missing.

Both fast and fallback updates lock the row. Dedicated updates to different fields in the same row serialize and retain both changes. Ordinary view UPDATE/DELETE raises `40001` when the old document or a business column was concurrently changed; retry the statement or transaction. Handle other PostgreSQL isolation errors normally. Use `increment_field` for counters: reading a value in the application and then calling `set_field` can still lose increments.

## Business columns and migration

The third `create_table` argument maps business column names to SQL type declarations, with at most 64 columns. Typmods, arrays and schema-qualified domains are supported. Values retain their native types; no additional NOT NULL constraints or defaults are added. Column names cannot be id/doc.

```sql
SELECT splitjson.create_table('public.orders',
    '[["stats","count"],["state"]]',
    '{"tenant_id":"bigint","note":"text","amount":"numeric(18,4)","created_at":"timestamptz"}');

INSERT INTO public.orders(id,doc,tenant_id,note,amount,created_at)
VALUES (1,'{"stats":{"count":0},"state":"new"}',100,'first',12.3456,now());
UPDATE public.orders SET note='changed',amount=20.1234 WHERE id=1;
SELECT splitjson.increment_field('public.orders',1,ARRAY['stats','count']);
SELECT * FROM public.orders; -- Business columns are visible; cold/hot/extra are hidden.

-- A separate migration example: copy an ordinary table into a new managed view.
CREATE TABLE public.old_orders (id bigint PRIMARY KEY, doc jsonb NOT NULL, tenant_id bigint);
INSERT INTO public.old_orders VALUES (1, '{"state":"new","stats":{"count":0}}', 100);
SELECT splitjson.migrate_table('public.old_orders','public.new_orders',
    '[["stats","count"],["state"]]');
```

`migrate_table(source,target,paths,doc_column DEFAULT 'doc',id_column DEFAULT 'id')` performs a snapshot copy of an ordinary table within a transaction and leaves the source unchanged. The identifier must be bigint and the document jsonb. Extra column data, types and typmods are copied. The last two arguments allow custom source column names. Invalid data rolls back both target DDL and the copy.

Migration does not copy defaults, NOT NULL constraints, indexes, foreign keys, triggers, column collations or permissions, and does not track later source writes. Before switching applications, arrange a write pause or synchronization, compare the data, and grant target permissions as needed. The source table is not automatically converted into a view.

## Hot field reads and query indexes

```sql
-- The installer creates a B-tree on a registered hot path.
SELECT splitjson.create_path_index('public.orders','orders_state_idx',ARRAY['state']);

-- Existing hot paths/subtrees read hot values; other paths restore the document.
SELECT splitjson.get_field('public.orders',1,ARRAY['state']);

-- Filter the hot column by JSONB equality; PostgreSQL can use the B-tree.
SELECT id,tenant_id,note FROM public.orders
WHERE id IN (SELECT splitjson.find_ids('public.orders',ARRAY['state'],'"new"'));

-- The installer can inspect the internal plan used by find_ids.
SELECT * FROM splitjson.explain_find_ids('public.orders',ARRAY['state'],'"new"');
```

`get_field` and `find_ids` honor statement/MVCC snapshots and require SELECT on the view's id/doc columns. Missing fields return SQL NULL; JSON null returns JSONB null. Reads follow native object/array paths, including negative indexes. Numeric paths search undeclared shapes through a document fallback when no candidate hot slot is present. `find_ids` returns bigint IDs without an ordering guarantee. Nonhot paths filter the restored logical document.

Query indexes support JSONB equality or native root text extraction. A missing SQL NULL does not match JSON null. Hot updates maintain the index, which may prevent HOT updates; cold TOAST can still be reused. PostgreSQL chooses indexes based on cost.

Load the module before planning to enable automatic SELECT rewriting. For a test session, run `LOAD` as the installer; administrators can configure `session_preload_libraries = 'pg_splitjson'` for application sessions. Installation and preload configuration apply to your chosen instance; the lab script configures only its temporary instance.

```sql
LOAD 'pg_splitjson';
SELECT splitjson.create_path_index('public.orders','orders_state_text_idx',ARRAY['state'],'text');
EXPLAIN SELECT id FROM public.orders WHERE doc->>'state'='new';
SET splitjson.enable_query_rewrite=off; -- Also invalidates cached plans.
SET splitjson.enable_query_rewrite=on;
```

Exact constant object extraction paths and typed array chains can map to hot columns. Dynamic paths, ambiguous numeric `#>`/`#>>` segments, a final `->0`/`->>0` and whole view-row references retain native behavior. Parameter comparison values are supported. View permissions and security barriers are preserved. See the [array and query guide](docs/roadmap.md).

## Internal storage and permissions

```text
Business view:                 id | complete doc(JSONB) | business columns
                                     restored on reads
Private splitjson_storage.s_N: id | cold(splitjson.cold) | hot_N(JSONB) | extra_N(native type)
                                    null placeholders    hot values     business mapping
```

Cold values contain a format version and the path list. Null placeholders are interpreted only at declared hot paths; there is no special JSON object that can collide with user data. When no fields match, the original JSONB payload is preserved with version/path envelope overhead. See the [storage format](docs/storage-format.md).

The extension installer creates managed tables. Grant permissions on the **view** to an existing application role `app_role`; do not grant access to the private schema, storage tables or metadata. This example continues using `events` from the quick start:

```sql
SELECT splitjson.grant_access('public.events','app_role','write');
```

Update APIs check the effective caller's view `doc` UPDATE privilege, including SET ROLE and SESSION AUTHORIZATION. Read APIs check SELECT on id/doc; managed deletion requires ownership of the view. Table creation, migration, query index management and plan inspection are installer operations. Superusers and the installer can inspect internal data.

A “storage index” means the hot-path layout declaration. `create_path_index` creates a separate, actual B-tree query index. They are managed separately.

## Build and validation

Run `python3 scripts/package-release.py --version 0.5.0` to create the source ZIP and SHA-256 file under `build_output/0.5.0/`.

Requirements: PG18 server headers/PGXS, a C compiler, make, and PostgreSQL's PL/pgSQL. Full validation also needs PG18 `pageinspect` for tests. Use an isolated PG18 installation prefix for these commands; `make install` writes to the selected installation:

```sh
make PG_CONFIG=/path/to/isolated/pg18/bin/pg_config
make PG_CONFIG=/path/to/isolated/pg18/bin/pg_config install
```

Full automated validation on the authorized remote environment:

```sh
./scripts/test-remote.sh root@10.10.10.131 /usr/local/pgsql-18.7 full
```

The script copies PostgreSQL to a unique `/tmp/pg_splitjson-lab.*` installation, verifies that installation paths do not point to the original prefix, and uses fresh PGDATA, a private Unix socket and `listen_addresses=''`. It starts the lab as the existing `pgsql` OS user; every `pg_ctl` operation targets only the lab PGDATA. It stops the lab on exit without connecting to, modifying or restarting an existing instance. Remote lab directories are retained and local results are under `.lab/`; database files and binaries are not committed.

Validation covers document round trips, batch writes, atomic increments, permissions, concurrency, index plans, TOAST pointer and chunk reuse, backup and recovery, and the 0.4.0 → 0.5.0 upgrade. [Validation report](docs/validation-050.md)

## Backup and limitations

Whole-database `pg_dump -Fc` / `pg_restore` has been verified. Metadata records qualified relation names; extension configuration tables and the naming sequence are dumped without depending on original database OIDs. For snapshot portability use `scripts/splitjson-portability.py`; for online layout changes use `scripts/splitjson-migrate.py`; for same-layout replication use `scripts/splitjson-replication.py`.

Managed views use fixed id/doc names and support additional business columns. To change hot paths, migrate to a new layout. Use `splitjson.drop_table` to remove a managed relation.

```sql
-- Run when the example data is no longer needed; remove view, storage and metadata.
SELECT splitjson.drop_table('public.events');
```

Native view `ON CONFLICT`, arbitrary view-DML translation, cross-layout logical reassembly and full ORM transparency are not provided. Managed RLS, id-only partitioning, online migration and same-layout logical replication are supported through their explicit APIs. A `pg_dump -t` of only a business view does not include all storage dependencies; use a whole-database backup or the reviewed logical export tools.

PostgreSQL MVCC still creates a new heap tuple. Small inline templates are copied with each row version, and large hot values may generate their own TOAST writes. The optimization avoids rewriting a large unchanged cold value; reading a complete JSON document requires reassembly, and ordinary UPDATE does not guarantee a fast update.

The official upgrade scripts provide the 0.1.0 → 0.2.0 → 0.3.0 → 0.4.0 → 0.5.0 chain. Earlier `pgjson` prototypes or altered layouts require a fresh installation and logical migration. [Upgrade instructions](RELEASE_NOTE.md#upgrade)

[OpenSpec](openspec/) records requirements, decisions and implementation work. The [arrays and query guide](docs/roadmap.md) describes implemented 0.4.0 behavior and remaining boundaries. General duality views are outside the project's scope. A changed layout still requires a new managed target and a planned logical migration; constraints and defaults are available for typed business columns.

## Multi-row updates and diagnostics in 0.4.0

```sql
SELECT * FROM splitjson.update_rows('public.orders',
  '[{"id":1,"operations":[{"op":"increment","path":["stats","count"],"delta":1},{"op":"set","path":["state"],"value":"ready"}]}]');
SELECT splitjson.explain_update('public.orders',1,
  '[{"op":"increment","path":["stats","count"]}]');
SET splitjson.track_execution=on;
SELECT splitjson.session_stats('public.orders');
SELECT splitjson.reset_session_stats('public.orders');
SELECT splitjson.create_compound_index('public.orders','orders_tenant_state',
  '{"keys":[{"column":"tenant_id"},{"path":["state"],"kind":"text","collation":"C"}],"include":["id"]}');
```

`update_rows` accepts up to 1000 distinct IDs and 64 ordered set/increment operations per ID. It locks in ID order, returns request order, checks optional revisions under the lock and writes each changed row once. Missing/RLS-hidden rows return `updated=false,revision=NULL`; a visible unchanged row retains its token. Any conflict or constraint error rolls back the entire call. Existing single-row Boolean APIs keep their row-found result contract. Route explanations are read-only and advisory; session counters are opt-in backend/role diagnostics and survive rollback. Compound plans retain PostgreSQL's cost-based choices and RLS security barriers. See the [0.4.0 implementation contract](docs/release-contract-040.md) for exact profiles, permissions and limits.

## 0.5.0 Multi-row upsert

```sql
SELECT * FROM splitjson.upsert_rows('public.orders',
  '[{"id":2,"doc":{"state":"ready"},"business":{"tenant_id":9}},
    {"id":1,"doc":{"state":"new"}}]');
```

Requests accept up to 1000 distinct IDs and 16 MiB of JSONB text. The extension validates the complete batch, processes rows by ascending ID and returns results in input order. Each item replaces the full document, with conflicts arbitrated only on id. Inserts use defaults for omitted business columns; conflict updates preserve omitted columns. **A permission, RLS or constraint error on any row rolls back the entire batch.** Grant access explicitly through `grant_access(...,'write')`. See the [0.5.0 development plan](docs/development-plan-050.md).

JSONL export/import and final replica comparison now stream ordered rows; imports batch within one transaction. WAL replay spills large source transactions to private bounded files and commits progress with target changes before acknowledgement. Exclusive backend-bound leases prevent two runners from advancing a task. Replication `recover` resumes journalled setup; `detach` cleans only owned resources and leaves the source fence unchanged.
