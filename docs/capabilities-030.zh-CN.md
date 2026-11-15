# PG SplitJSON 0.3.0 实施指南

[English](capabilities-030.md) | **简体中文** · [开发计划](development-plan-030.zh-CN.md)

PG SplitJSON 0.3.0 已针对 PostgreSQL 18.6/Linux x86_64 完成，并进入源码发行门禁。安装 `pg_splitjson`，公共 SQL 使用 `splitjson`。实现保持业务视图位于私有存储之上，区分 SQL NULL 与 JSON null，许可证为 Apache 2.0。最终 lab 证据见[validation-030](validation-030.zh-CN.md)。

## 调用者身份、RLS 与写入

公共数据 API 是 SECURITY INVOKER C 入口，在访问私有元数据前捕获 `GetUserId()`；PostgreSQL 原生 RLS、USING/WITH CHECK、安全屏障、MVCC、`SET ROLE`、`SESSION AUTHORIZATION`、预备计划失效和 COPY 保持生效。安装者 API 从 id、业务列、声明热值和受控身份标记编译策略表达式，拒绝 cold/doc、子查询、动态路径和用户函数。应用没有私有存储及元数据 ACL。

主要公共接口包括 `enable_rls`、`set_policy`、`drop_policy`、`grant_access`、`row_revision`、`set_fields_if_revision`、`apply_patch`、`merge_patch` 和 `upsert_document`。版本令牌格式为 `epoch:id:revision`，过期令牌返回 `40001`。每次物理写入推进独立于 cold 的非循环序列；导入、恢复和接管会轮换代际。精确热更新不读取或赋值 cold，批量只写一次，numeric 增量在同一行锁内计算。

JSON Patch 遵循 RFC 6901/6902，支持六种操作和 0–64 个操作；同时支持 RFC 7396 Merge Patch。根删除、非法指针、数组边界、test 失败和类型错误保留原生错误语义。空 Patch/纯 test 不写入。业务视图 `ON CONFLICT` 明确不支持，请使用 `upsert_document`。

## 分区、索引与查询

`create_partitioned_table` 只支持 `id bigint` HASH 或 RANGE 父表。RANGE 叶使用 bigint 边界，可通过受控 API 创建、挂接和解除挂接，解除后数据仍保留。不支持子分区、foreign 叶或其他分区键。父/叶索引规划和原生分区裁剪已验证。

热路径索引支持 JSONB、带显式 collation 的 text、numeric 和 boolean guard。缺失、JSON null 与错误 JSON 类型有区别。`find_ids`、`find_ids_range`、`get_field`、常量热祖先后缀提取和 SELECT 精确路径自动改写均遵守调用者权限与 MVCC。危险 cast、动态路径、角色相关谓词和任意连接保留 PostgreSQL 原生计划。需要在规划前加载 `pg_splitjson` 才启用改写，关闭改写仍返回正确原生结果。

## 快照可移植性

`migration_plan`、`migrate_layout`、`export_manifest`、`export_rows`、`import_manifest` 和 `import_row` 把受管关系复制到新目标，不修改源。单关系 JSONL 工具使用一个 REPEATABLE READ 快照、类型化业务值的原生 text 输出、SHA-256/行数尾记录和事务导入。完整导出要求完整 SELECT/RLS 授权，子集导出显式标记。默认值、NOT NULL、注册的检查/索引、collation、策略和 ACL 都是 opt-in 声明项；函数、序列、外键、未注册依赖和角色创建需要人工处理，不执行清单 SQL。

## 在线布局迁移

`prepare_online_migration(source,target,paths,options)` 登记专属逻辑槽和 fenced follower 目标。`scripts/splitjson-migrate.py` 在复制期间保持导出快照，保存 unchanged 外部 TOAST 的原布局状态，校验 v1 解码器，按完整源事务应用，并在确认 WAL 前同时提交目标/进度。`migration_status` 报告源指纹、保留字节、槽 WAL 状态、进度和最终屏障证据。`abort` 只删除任务自己的槽/状态。`complete` 要求源原生写屏障、已确认最终 LSN 和逻辑行完全相等，再轮换目标代际并保留源。已包含真实进程和 PostgreSQL 崩溃/恢复测试。

## 同布局逻辑复制

`replication_manifest` 包含 PG18/扩展版本、存储列、路径、cold 格式、分区选项、布局指纹和 publication-root 规则。`prepare_replica_manifest` 以完全相同的私有存储名/布局创建全新目标。`scripts/splitjson-replication.py` 创建只发布存储行的 publication/subscription，报告原生 worker/同步/槽/WAL 状态，支持暂停/恢复，并只清理登记资源。原生 apply 保留源 revision 并跳过拆分触发器；应用 RLS/ACL 在订阅端本地生效。`takeover` 要求源写屏障标记、最终确认 LSN、零 worker、逻辑行完全相等和 `check_all`，然后轮换目标代际。同布局要求 PG18.6/0.3.0。DDL、策略、ACL、凭据、角色、跨布局重组和多主写入不会隐式发生。

## 恢复与限制

pg_dump/restore、即时崩溃恢复、命名点 PITR、物理流复制和提升使用普通 heap/WAL/TOAST 路径。恢复后调用 `reinitialize_table(table,reason)`，reason 为 `restore`、`recovery`、`import` 或 `takeover`，再执行 `check_all(true)`。物理副本保持相同 ABI/minor。

支持 1–64 条互不重叠路径，每条最多 64 段，含固定非负数组下标；最多 64 个业务列和 64 个 Patch 操作。不支持动态通配槽、任意动态查询路径、UUID/复合标识、非 id 分区键、跨大版本物理升级、跨布局自动逻辑复制、原生视图 `ON CONFLICT`、通用 ORM 透明和 Oracle 风格 duality view。通用 duality view 不属于项目范围，也不作为未来里程碑。
