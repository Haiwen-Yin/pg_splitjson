Historical snapshot before array/query-rewrite implementation; see [current validation](validation.md).

# PG SplitJSON 0.1.0 validation report

**English** | [简体中文](validation-early-010.zh-CN.md) · [Documentation](README.md)

The renamed PostgreSQL Split JSON Storage Extension and its three areas of enhancement passed full validation on an isolated PG18.6 instance at **2026-10-04 08:12 UTC**. The installation identifier is `pg_splitjson`, extension version **0.1.0**, and SQL API schema `splitjson`.

Raw logs are in [validation/pg-splitjson-0.1.0](validation/pg-splitjson-0.1.0/). The earlier `pgjson` [prototype report](validation-prototype.md) (Chinese) and logs remain unchanged.

## Environment and isolation

- Host 10.10.10.131, Linux x86_64, PG18.6, GCC 8.5.0, 64-bit.
- Isolated installation: `/tmp/pg_splitjson-lab.m54zxV/pgsql`.
- Isolated PGDATA: `/tmp/pg_splitjson-lab.m54zxV/data`.
- Private socket: `/tmp/pg_splitjson-lab.m54zxV/runtime/socket`, port 65418, no TCP listener.
- wal_compression=off, full_page_writes=on, block_size=8192.
- Copied pg_config lib/share paths and resolved directories were confirmed inside the new lab prefix.
- At the end of this validation, all instances from the run had stopped; the original instance, PID 1858973, was still running. No pg_splitjson library/control files were installed into `/usr/local/pgsql-18.6`, and no connection or control command targeted the original instance.
- The lab script stops only its own PGDATA on exit/signals and reports an error if shutdown fails.

## Update capabilities

| Check | Result |
| --- | --- |
| Base regression | 256 heterogeneous documents, missing/null, path limits, DML, permissions and rollback passed |
| Hot batches | Multiple fields and last-value-wins duplicates passed; an audit trigger confirmed one physical UPDATE |
| Mixed batches | Ordered ancestor/descendant, hot/cold and first-time creation passed with one final UPDATE |
| Batch failure | A later invalid array path, invalid request or exceeded limit failed the entire batch without partial changes |
| Numeric increments | Positive/negative fractions and numeric values beyond double precision remained exact; missing/nonnumeric targets and nonfinite deltas were rejected |
| Concurrent increments | Three sessions each committed 100 increments independently; final count 300 with no loss |
| Concurrent batches | Batch assignments and increments serialized with both results preserved |
| MVCC | get_field/find_ids and the view retained old values in an older REPEATABLE READ snapshot |

Evidence: [semantic.log](validation/pg-splitjson-0.1.0/semantic.log), [features.log](validation/pg-splitjson-0.1.0/features.log), [concurrency.log](validation/pg-splitjson-0.1.0/concurrency.log).

## Business columns and migration

UUID, varchar/numeric typmods, microsecond timestamptz, bytea, SQL arrays containing NULL, quoted column names with spaces and domain values passed native value transfer. Business-column UPDATE preserved JSON, and JSON APIs preserved all business values.

Migration preserved logical rows, extra column data and type modifiers without modifying the source. Custom source id/doc names worked. SQL NULL documents and duplicate IDs rolled back both target DDL and copying. A view JSON UPDATE waiting for a concurrent business-column write raised 40001, preventing the old business values from overwriting the committed values.

Migration copies data and types, not constraints, defaults, permissions, indexes, collations or continued source writes. Tests and documentation specify this boundary.

## Queries and indexes

After creating a hot-field B-tree on a 10,000-row table, `explain_find_ids` returned the following plan for the query used by find_ids:

```text
Index Scan using query_state_idx on s_11
  Index Cond: (hot_1 = '"s_101"'::jsonb)
```

Registered paths read hot columns directly. Nonhot equality results matched filtering on complete JSONB documents. JSON null searches excluded missing values; the index reflected hot updates. Application readers could query but could not create indexes or inspect internal plans. Roles without view permissions were denied.

These optimizations use get_field/find_ids; automatic rewriting of ordinary JSON predicates is not implemented. Query index maintenance adds WAL and may prevent HOT updates.

## TOAST and backup/restore

After repeated hot updates to a roughly 256 KiB cold document, the raw 18-byte external TOAST pointer and chunk_id/chunk_seq/byte digests remained unchanged. Further checks confirmed cold reuse for batches, numeric increments, hot updates with a B-tree, and business-column-only updates. Updating an ordinary JSON path changed the pointer as expected and preserved all hot values.

A whole-database pg_dump/pg_restore into a new database retained basic reads/writes, batches/increments, typed business columns, new table creation, domains, source migration and hot query indexes. These did not depend on original relation OIDs.

Evidence: [physical.log](validation/pg-splitjson-0.1.0/physical.log), [restore.log](validation/pg-splitjson-0.1.0/restore.log). Compilation had no warnings: [build.log](validation/pg-splitjson-0.1.0/build.log). The lab stopped normally: [shutdown.log](validation/pg-splitjson-0.1.0/shutdown.log).

## WAL comparison

The workload used approximately 262186 bytes of JSONB, fillfactor=70 and EXTERNAL payload storage. Each arm began with CHECKPOINT, then updated counter 300 times in one session and one transaction:

| Implementation | Updates | WAL bytes | Total elapsed time |
| --- | ---: | ---: | ---: |
| Native JSONB | 300 | 86,799,584 | 968.861 ms |
| PG SplitJSON exact hot path | 300 | 64,120 | 25.284 ms |

The WAL ratio was 1353.71 and elapsed-time ratio 38.32; final logical documents matched. See [benchmark.log](validation/pg-splitjson-0.1.0/benchmark.log). These numbers describe this workload and single-session setup, not production throughput. Timings include small measurement-statement overhead; WAL is an instance-level LSN difference and may include background records. Independent commit costs, document reassembly reads, different compression settings and long-term bloat were not measured.

## Reproduction

```sh
cd /root/pg-json
./scripts/test-remote.sh
```

Each run uses a fresh installation and data directory without connecting to or controlling the original instance. Full logs and backups are retained locally under `.lab/`; Git includes only small validation logs.
