# PG SplitJSON 0.5.0 生产运行手册

[English](production-runbook.md) | **简体中文** · [文档目录](README.zh-CN.md)

本手册面向 Linux x86_64 上的 PostgreSQL 18.7 与 `pg_splitjson` 0.5.0。扩展采用 Apache 2.0，安装名为 `pg_splitjson`，SQL 位于 `splitjson`。安装、升级、布局迁移、复制和恢复均由安装者执行。所有访问数据库的进程必须使用完全相同版本的扩展库和 SQL。

## 前置检查与安装

1. 确认 `SELECT version()` 为 PostgreSQL 18.7，并记录 `pg_config --version`、ABI、操作系统、架构和扩展库路径。
2. 在主库、物理备库、逻辑订阅端和恢复目标安装相同的 0.5.0 库与 SQL。重新连接加载过旧共享库的会话。
3. 使用自动查询改写的会话在规划前加载 `pg_splitjson`（`session_preload_libraries` 或 `LOAD`）；其他 API 使用正常扩展 SQL 入口。
4. 以安装者创建受管关系和路径索引。用 `splitjson.grant_access` 只授予所需业务视图/API 权限，绝不授予 `splitjson_storage`、`splitjson._tables` 或私有函数。
5. 执行 `SELECT splitjson.check_all(true);`，检查 `splitjson.table_stats()`，并建立 WAL、锁、vacuum 和膨胀基线。

## 安全与 RLS

只通过安装者 API 使用 `enable_rls`、`set_policy` 和 `drop_policy`。策略表达式由原生 PostgreSQL 解析，只能使用 id、业务列、声明的热值和批准的身份表达式；cold/doc、子查询、动态路径和用户函数会被拒绝。公开 C 入口在访问私有元数据前捕获真实调用者，因此 USING/WITH CHECK、`SET ROLE`、`SESSION AUTHORIZATION`、预备计划、安全屏障和 MVCC 保持 PostgreSQL 原生行为。应为每个应用角色测试，包括 `row_security=off`、BYPASSRLS 和 FORCE RLS。

## 升级、备份与恢复

用 `ALTER EXTENSION pg_splitjson UPDATE TO '0.5.0';` 事务升级支持的目录，然后执行 `check_all(true)`。0.1.0 → 0.2.0 → 0.3.0 → 0.4.0 → 0.5.0 路径保留旧 API OID、公开行类型和原始 cold 值；未知或漂移布局会被拒绝。使用整库 `pg_dump -Fc`/`pg_restore` 或物理备份；对业务视图执行 `pg_dump -t` 不会包含私有存储依赖。恢复、PITR、物理提升或逻辑接管后，在重新开放写入前调用 `reinitialize_table(table,'restore'|'recovery'|'takeover')`，它只提升代际并在保留版本之上初始化序列，不重写 cold。重新开放流量前执行 `check_all(true)` 并比较业务视图行。

## 在线布局迁移

`splitjson.prepare_online_migration` 创建新的 follower 目标和专属逻辑槽。将 libpq 环境配置为目标连接，运行 `python3 scripts/splitjson-migrate.py start --source public.events --target public.events_v2 --paths '[["state"],["items",0]]'`。运行器在回填期间保持导出快照，按完整源事务应用，保存 unchanged TOAST 的原布局状态，把目标行与进度一起提交，随后确认槽。`status` 报告保留字节数、槽/WAL 丢失、源指纹和屏障证据；`abort` 只删除任务自己的槽并保留源/部分目标供检查。最终切换用 `complete` 建立源 ACCESS EXCLUSIVE 写屏障，追平最终 LSN、比较逻辑行、轮换目标代际并保留已加屏障的源。应用必须显式切换流量，扩展不会重命名源视图。

## 同布局逻辑复制

使用 `scripts/splitjson-replication.py`，通过 libpq `service` 或 passfile 引用连接；不要把密码放入命令行、清单或报告。`prepare` 传递清单并以相同物理名称/布局创建新的私有存储关系。`start` 创建显式命名的存储 publication/subscription；不发布业务视图和扩展目录。`status` 报告原生订阅 worker、关系同步、发布端槽/WAL 保留和错误。`stop`/`resume` 控制原生 worker。`takeover` 要求源 `fence_writes` 屏障、复制到订阅端的私有标记、最终确认 LSN、零活跃 worker、逻辑行完全相等以及 `check_all`，随后轮换目标代际并启用本地热 API。源仍保留并保持 fenced。`detach` 只清理登记的 publication、subscription、槽和标记。

RLS 和 ACL 在订阅端显式部署。原生 apply 保留源物理 revision 并跳过拆分触发器；应用角色仍受订阅端本地策略约束。DDL、路径变化、索引、策略、凭据和角色不会隐式复制。0.5.0 验证使用两端均为 PostgreSQL 18.7、扩展版本与布局均匹配的配置，未测试混合小版本复制拓扑。跨布局自动重组、多主写入和发布业务视图均不支持。

## 日常操作与回滚

专用热 API 更新现有标量/对象/数组热路径时不读取或赋值 cold。`set_fields` 只写一次；`increment_field` 在同一行锁内读取并计算。文档替换和结构变化走原生 JSONB 回退。根据统计信息监控索引有效性并执行 `VACUUM (ANALYZE)`/`REINDEX`。迁移/复制保留窗口内保留源关系。回滚时停止流量，恢复最近验证过的备份或切换到保留源；不要原地降级扩展目录。

原生视图 `ON CONFLICT`、任意视图 DML 翻译、非 id 分区键、跨大版本物理升级、跨布局逻辑重组、多主操作和通用 Oracle 风格 duality view 不属于本扩展。

## 批量更新与有界工具

`update_rows` 是一个多 ID 原子请求，可重试冲突应重试整个事务。请求最多持有 1000 个行锁，持锁时间可能长于单 ID；根据实测尾延迟选择批次大小。用可选 expected revision 检查应用状态是否过期。`updated=false` 带令牌表示可见但无变化；NULL 令牌表示缺失/隐藏。建议性路由及非事务会话计数不能证明事务已提交。

使用 CLI JSONL 工具完成有界导出/导入。默认结果行上限 8 MiB（`--max-row-bytes` 1024–67108864），必须先序列化一个原生结果行才能拒绝超大值，服务器仍可能为一个大 JSON 值分配完整内存。导入 `--batch-rows` 为 1–128，`--batch-bytes` 为 1–4194304（默认 128/4194304）；SQL 批次上限仍为 8 MiB。为导入 WAL 和整个目标事务留出空间。对同一文件描述符读取两遍，提交前重新校验 checksum；失败时回滚 DDL 和全部批次。取消或丢失的快照必须重新开始，不能换快照续接。

在线重放每次解码 4096 条变化加末尾完整源事务，服务器 work_mem 为 4 MiB、PostgreSQL 临时文件上限 1 GiB。客户端默认缓冲 1 MiB 后溢写私有文件，每个源事务上限 1 GiB，行/事件默认接受 8 MiB。事务超限、磁盘满、取消和断连保留源数据；此前完整源事务可能已提交，但源事务的一部分不能单独在目标提交。恢复资源后从已提交进度继续。丢失初始复制快照或槽失效需重建。禁止手工把槽推进到已提交任务进度之后。

迁移 `start`、`advance` 和 `complete` 接受 `--memory-bytes`（1024–67108864，默认 1048576）、`--spill-bytes`（内存阈值–17179869184，默认 1073741824）、`--max-row-bytes`（1024–67108864，默认 8388608）、`--spool-dir` 及 `--lease-seconds`（1–3600，默认 300）。选择操作员专属且空间充足的私有溢写目录。`start --copy-batch-rows` 为 1–10000（默认 1000）。PostgreSQL 解码 work_mem/临时文件上限独立保持 4 MiB/1 GiB；提高客户端上限不能绕过服务器上限。

任务所有权由绑定后端的过期令牌和独占会话 advisory lock 共同保证，TTL 为 300 秒。运行器在写入、进度、COMMIT 和确认前检查归属；单个长操作可能超过 TTL，需检查后重试。仍存活但已过期的持有者保留会话锁：仅取消/终止*已登记的运行器后端*，或等待断连后再替换，不抢改记录、不释放其他后端。后端退出释放锁，新领取生成新令牌。租约不进入 dump。原生复制先登记意图，再跨库执行；本地表/publication/subscription 的归属标记在事务中写入，槽单独创建，校验所有权后才启用 worker。

```sh
# 所有端点必须是操作员明确选择的 SplitJSON 数据库。
python3 scripts/splitjson-replication.py recover --source-service publisher_service --source public.source --target public.replica
# 仅在检查已登记槽的名字/plugin/database 和故障点后使用：
python3 scripts/splitjson-replication.py recover --source-service publisher_service --source public.source --target public.replica --adopt-slot
python3 scripts/splitjson-replication.py detach --source-service publisher_service --source public.source --target public.replica
```

`recover` 复用已登记资源名。在原生槽创建与日志确认之间崩溃属于明确的歧义状态；普通恢复拒绝，需显式 `--adopt-slot`。已确认的槽后来丢失则需重建。`detach` 禁用并等待 worker，解除 subscription 的槽关联后删除，仅清理已登记且归属标记吻合的资源；归属或活跃状态异常则停止并要求检查。部分清理后可重入，保留源数据和写屏障，不把部分 follower 转成可写表。最终精确比较失败会保留源屏障及目标保护。切换前核验完整有序 ID/文档/类型值、最终 LSN 和零 worker；单靠 hash 不足以接管。

复合并发索引需先声明类型化路径 guard，审阅 `compound_index_ddl` 各条语句，在外部事务之外执行，最后登记。分区父索引用 ONLY 创建，并挂接并发构建的叶索引。验证 `check_all(true)` 和实际 EXPLAIN；默认成本可能选择 Bitmap + Sort。索引增加 WAL、抑制 HOT，即便 cold TOAST 仍复用。删除索引保留类型 guard。通过 `compound_indexes` 复制定义前需检查唯一性/collation 和目标数据。

## PostgreSQL 18.7 兼容性补充

[PG18.7 报告](compatibility-pg18.7-040.zh-CN.md)验证了 PG18.7 新编译和正常小版本重启时保留的 PG18.6 数据/库。两个共享库及 control/SQL 必须安装至实际 PG18.7 前缀；只更换 PostgreSQL 可执行程序不会把扩展部署到新前缀。已有扩展若已经是 0.4.0，单独从 18.6 → 18.7 不需要 ALTER EXTENSION 或布局迁移。部署时使用选定 PG18.7 pg_config 重编译，在相关节点保持文件一致，操作员维护重启后验证 check_all 和业务行为。兼容性测试未改变任何已有安装或实例。

## 0.5.0 批量 upsert

安装 0.5.0 文件并重新连接加载过旧库的会话后，在维护窗口事务升级并执行完整检查。为需要使用 `upsert_rows` 的应用角色重新运行 `splitjson.grant_access(...,'write')`。[升级说明](../RELEASE_NOTE.zh-CN.md#升级)

每个请求最多 1000 个不同 ID，JSONB 文本最多 16 MiB。接口按 ID 升序写入，按请求顺序返回 revision。任一行失败，整个调用回滚。若客户端断开时无法确认事务是否提交，先核查业务状态。重放已提交的 upsert 会再次写入并推进 revision。[API 参考](api-reference.zh-CN.md#050-批量-upsert)
