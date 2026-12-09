# PG SplitJSON 0.4.0 compatibility with PostgreSQL 18.7

**English** | [简体中文](compatibility-pg18.7-040.zh-CN.md) · [Support matrix](support-matrix.md)

**No compatibility defect was found in the tested PostgreSQL 18.7/Linux x86_64 builds.** The complete suite passed after building the unchanged 0.4.0 source against PG18.7. A separate retained-PGDATA upgrade from PG18.6 to PG18.7 also passed with unchanged PG18.6-built `pg_splitjson.so` and `pg_splitjson_decode.so`. No runtime C, generated SQL, control/version or storage-format change was needed; extension version stays 0.4.0.

There is a separate deployment gap: at inspection time, both new PG18.7 installation prefixes lack the SplitJSON shared libraries and control/install SQL. Compatibility is verified in private labs; the existing server has not been provisioned or queried by this work.

## Environment and scope

Tests ran on 2026-11-15 on 10.10.10.131, Linux 4.18.0-553.el8_10.x86_64. `/usr/local/pgsql-18.7` supplies the PG18.7 binaries/headers. The host's `/usr/local/pgsql` symlink points to `/usr/local/pgsql-18.7-chuanxu`; its `bin/postgres`, `postgres.h` and `pg_config.h` SHA-256 values match the tested installation. This comparison identifies those binaries/headers, not every installed module or a running instance's configuration.

Every database action used `scripts/test-remote.sh` and fresh `/tmp/pg_splitjson-lab.*` installations/PGDATA with private Unix sockets and TCP listening disabled. Only these owned lab clusters were started/stopped. Both labs stopped normally; no existing PG instance was connected to, installed into, altered, stopped or restarted. No local PostgreSQL server was started.

The tested runtime source is release commit `2a88378` (0.4.0). Test harness additions only introduce the reproducible minor-upgrade profile. Storage semantics and public APIs are unchanged; this verification does not require a new OpenSpec behavior change.

## Results

| Gate | Lab | Result |
| --- | --- | --- |
| PG18.7 PGXS compile/install | `mbzEPP` | Both modules build without compiler warnings and install into the private prefix |
| Full PG18.7 suite | `mbzEPP` | `All checks passed.`; production regression 1/1, 5,000-operation differential checks, old upgrades and transactional 0.3.0 → 0.4.0 upgrade |
| Security / storage / query | `mbzEPP` | ACL/RLS/MVCC, arrays, multi-ID concurrency/revisions, one physical write per changed row, actual compound-index plans, prepared invalidation and indexed cold pointer/chunk reuse pass |
| Lifecycle / recovery | `mbzEPP` | Whole-database dump/restore, bounded import/export, WAL spill/ENOSPC, competing runners, journalled replication recovery, exact fenced takeover, security/WAL gates and crash/PITR/physical promotion pass |
| Retained PG18.6 → PG18.7 PGDATA | `IDB65n` | Same rows, business types, revision tokens, cold bytes/raw 18-byte external pointers/TOAST chunks, API OIDs and compound-index registration before and after |
| Old-library execution on PG18.7 | `IDB65n` | Original library hashes match across restart; retained RLS/ACL, indexed multi-row hot writes, nonhot/array repack and `check_all(true)` pass without ALTER EXTENSION |
| Old decoder across minor upgrade | `IDB65n` | Completed snapshot and pending pre-upgrade WAL retained; replay of pre/post-upgrade writes and exact fenced migration cutover pass |

The minor-upgrade check uses a clean shutdown, copies PG18.7 into the lab, carries forward only the lab's own 0.4.0 extension files, and restarts the same PGDATA under PG18.7. It performs no dump/restore or `pg_upgrade`. The logical decoding slot is retained, and its unacknowledged source update is actually applied after restart.

The full suite exercises the PG18.7-built libraries; the retained-data supplement exercises PG18.6-built libraries on PG18.7 with the stated fixtures. This does not certify every compiler option, dependency build, custom module, mixed-minor replication topology or user database. No new TPS or memory comparison was run; the existing benchmark/memory results remain PG18.6 measurements.

## Required deployment files

Read-only inspection found all four entries absent under **both** `/usr/local/pgsql-18.7` and `/usr/local/pgsql-18.7-chuanxu`:

```text
lib/pg_splitjson.so
lib/pg_splitjson_decode.so
share/extension/pg_splitjson.control
share/extension/pg_splitjson--0.4.0.sql
```

Install the matching extension files into the PG18.7 prefix selected for the actual server. The following are operator instructions for a clean source tree on the PG server, not commands executed against an existing installation in this verification:

```sh
make PG_CONFIG=/usr/local/pgsql-18.7-chuanxu/bin/pg_config
make PG_CONFIG=/usr/local/pgsql-18.7-chuanxu/bin/pg_config install
```

If reusing a directory with old build products, clean those products before compiling against the selected headers. `make install` also installs the official historical SQL/upgrade chain. Follow the maintenance-window/backups/session-recycle instructions in the [runbook](production-runbook.md); provision the same 0.4.0 files on all relevant nodes. In an existing database already at extension 0.4.0, changing PostgreSQL's minor version alone does not require `ALTER EXTENSION ... UPDATE`, a layout rewrite or data migration. Check `check_all(true)` and application behavior after installing/restarting under the intended build. No such action was performed on the user's existing database.

## Evidence and reproduction

Compact raw logs: repository directory `docs/validation/pg-splitjson-0.4.0-pg18.7/`, including build/installcheck/capability/concurrency/planning/physical/upgrade/restore/online/replication/security/WAL/recovery logs, `minor-upgrade.log`, environment/shutdown logs and `installation-inspection.log`.

```sh
./scripts/test-remote.sh root@10.10.10.131 /usr/local/pgsql-18.7 full
./scripts/test-remote.sh root@10.10.10.131 /usr/local/pgsql-18.6 minor-upgrade /usr/local/pgsql-18.7
```

The second command requires both toolchain sources and swaps only the installation inside its newly created lab. Existing 0.1.0–0.4.0 source ZIPs remain unchanged. The 0.4.0 ZIP SHA-256 stays `8cf4c0ed90a552752b115c4dab053c0e5c59f1a3b0d56415227d493a6f649c53`; the new test/report live in the repository and have not been repackaged into that archive. No tag, push or upload was performed.
