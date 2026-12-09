# PG SplitJSON 0.4.0 与 PostgreSQL 18.7 兼容性验证

[English](compatibility-pg18.7-040.md) | **简体中文** · [支持矩阵](support-matrix.zh-CN.md)

**在实测的 PostgreSQL 18.7/Linux x86_64 构建上，未发现兼容性缺陷。** 未修改的 0.4.0 源码在 PG18.7 下编译后通过完整套件；另一次保留 PGDATA 的 PG18.6→PG18.7 升级也通过，继续使用原 PG18.6 编译的 `pg_splitjson.so` 和 `pg_splitjson_decode.so`。无需修改运行 C、生成 SQL、control/版本或存储格式，扩展仍为 0.4.0。

另有一个部署缺项：检查时两个新 PG18.7 安装前缀均缺少 SplitJSON 共享库及 control/安装 SQL。兼容性已在私有实验验证，本次没有向现有服务器部署，也未查询其数据库。

## 环境与范围

2026-11-15，在 10.10.10.131 的 Linux 4.18.0-553.el8_10.x86_64 上测试。PG18.7 二进制/头文件来自 `/usr/local/pgsql-18.7`。服务器 `/usr/local/pgsql` 软链接指向 `/usr/local/pgsql-18.7-chuanxu`，其 `bin/postgres`、`postgres.h` 和 `pg_config.h` 的 SHA-256 与被测安装一致。这只识别这些二进制/头文件，不代表核验全部已安装模块或运行实例配置。

全部数据库操作通过 `scripts/test-remote.sh`，新建 `/tmp/pg_splitjson-lab.*` 安装/PGDATA，使用私有 Unix socket 并关闭 TCP 监听。只启动/停止自己的实验集群。两个实验均正常关闭，没有连接、安装到、修改、停止或重启任何已有 PG 实例，没有启动本机 PostgreSQL。

运行源码为发行提交 `2a88378`（0.4.0），测试脚本仅新增可复现的小版本升级 profile。不改变存储语义或公开 API，本次验证不需要新增 OpenSpec 行为变更。

## 结果

| 门禁 | 实验 | 结果 |
| --- | --- | --- |
| PG18.7 PGXS 编译/安装 | `mbzEPP` | 两个模块编译无警告，安装至私有前缀 |
| PG18.7 完整套件 | `mbzEPP` | `All checks passed.`；production 回归 1/1、5000 操作差分、旧升级链及事务化 0.3.0 → 0.4.0 升级 |
| 安全 / 存储 / 查询 | `mbzEPP` | ACL/RLS/MVCC、数组、多 ID 并发/revision、每变化行一次物理写、真实复合索引计划、prepared 失效及带索引 cold 指针/分块复用均通过 |
| 生命周期 / 恢复 | `mbzEPP` | 整库 dump/restore、有界导入导出、WAL 溢写/ENOSPC、运行器竞争、带步骤日志的复制恢复、精确屏障接管、安全/WAL 门禁及 crash/PITR/物理提升均通过 |
| 保留 PG18.6 → PG18.7 PGDATA | `IDB65n` | 前后业务行、类型、版本令牌、cold 字节/真实 18 字节外部指针/TOAST 分块、API OID 和复合索引登记一致 |
| PG18.7 运行旧库 | `IDB65n` | 重启前后原库 hash 一致；原有 RLS/ACL、带索引多行热更新、非热/数组重打包及 `check_all(true)` 均通过，未执行 ALTER EXTENSION |
| 跨小版本继续使用旧解码器 | `IDB65n` | 保留已完成快照及待重放的升级前 WAL；升级前后写入的重放及精确屏障迁移切换均通过 |

小版本升级实验先正常关闭集群，把 PG18.7 复制到实验目录，仅带入实验自己的 0.4.0 扩展文件，再用 PG18.7 启动同一 PGDATA。不使用 dump/restore 或 `pg_upgrade`。逻辑解码槽保留，升级前未确认的源更新确实在重启后应用。

完整套件覆盖 PG18.7 编译的库；保留数据补充覆盖 PG18.6 编译的库在 PG18.7 下运行所列 fixture。不代表认证所有编译参数、依赖构建、自定义模块、混合小版本复制拓扑或用户数据库。本次没有新做 TPS 或内存对比，既有基准/内存数字仍是 PG18.6 实测。

## 需要部署的文件

只读检查发现，**两个目录** `/usr/local/pgsql-18.7` 和 `/usr/local/pgsql-18.7-chuanxu` 下均缺少这四项：

```text
lib/pg_splitjson.so
lib/pg_splitjson_decode.so
share/extension/pg_splitjson.control
share/extension/pg_splitjson--0.4.0.sql
```

需将匹配的扩展文件安装至实际服务器使用的 PG18.7 前缀。以下是供操作员在 PG 服务器干净源码目录中执行的说明，本次没有对已有安装执行：

```sh
make PG_CONFIG=/usr/local/pgsql-18.7-chuanxu/bin/pg_config
make PG_CONFIG=/usr/local/pgsql-18.7-chuanxu/bin/pg_config install
```

若复用带旧构建产物的目录，先清理这些产物，再使用选定头文件编译。`make install` 同时安装正式历史 SQL/升级链。按[运行手册](production-runbook.zh-CN.md)安排维护窗口、备份和会话替换，在相关节点部署相同 0.4.0 文件。已有数据库若扩展已经是 0.4.0，单独改变 PostgreSQL 小版本不需要执行 `ALTER EXTENSION ... UPDATE`、重写布局或迁移数据。安装并以目标构建重启后检查 `check_all(true)` 和业务行为。本次未对用户现有数据库执行这些操作。

## 证据与复现

精简原始日志在仓库 `docs/validation/pg-splitjson-0.4.0-pg18.7/`，包括 build/installcheck/能力/并发/规划/物理/升级/恢复/online/replication/安全/WAL/recovery 日志、`minor-upgrade.log`、环境/关闭日志及 `installation-inspection.log`。

```sh
./scripts/test-remote.sh root@10.10.10.131 /usr/local/pgsql-18.7 full
./scripts/test-remote.sh root@10.10.10.131 /usr/local/pgsql-18.6 minor-upgrade /usr/local/pgsql-18.7
```

第二条命令要求两个工具链来源，只替换它自己新建实验内的安装。0.1.0–0.4.0 既有源码 ZIP 保持不变。0.4.0 ZIP SHA-256 仍为 `8cf4c0ed90a552752b115c4dab053c0e5c59f1a3b0d56415227d493a6f649c53`，新增测试/报告记录于仓库，未重新装入该包。没有 tag、push 或上传。
