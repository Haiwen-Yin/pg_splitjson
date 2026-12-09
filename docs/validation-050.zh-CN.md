# PG SplitJSON 0.5.0 发行验证

[English](validation-050.md) | **简体中文** · [文档目录](README.zh-CN.md)

本文记录 0.5.0 多行 upsert API 的实现验收，目标为 PostgreSQL 18.7/Linux x86_64。所有数据库测试均通过 `scripts/test-remote.sh`，在授权主机 `/tmp/pg_splitjson-lab.*` 下新建私有安装、PGDATA 和 socket。

## 结果

- PG18.7 PGXS 构建、生成 SQL 检查和既有 `installcheck` 回归通过。
- 完整隔离套件通过，包括语义与数组/查询改写、RLS 和规划器检查、并发、物理 TOAST 复用、备份恢复、crash/PITR、在线迁移及同布局逻辑复制。
- `upsert_rows` 边界测试通过，覆盖空批、超过 1000 行或 16 MiB 的请求拒绝、SQL NULL 与 JSON null、畸形项、重复/越界 ID、未知业务列和类型化值。
- 插入默认值与冲突行为通过。id 冲突时替换完整文档，更新显式提供的业务列并保留省略列；非 id 唯一约束错误保留 PostgreSQL 原生 SQLSTATE。
- 后续行错误会回滚前序文档/业务列写入和 revision。四个并发客户端以相反请求顺序完成，结果保持输入顺序，每个 id 只有一行。
- ACL、缺少业务列授权、RLS 插入/更新策略、隐藏冲突、写屏障和仅按 id 的 HASH 分区路由通过。
- 0.4.0 → 0.5.0 事务升级的回滚与提交通过。检查比较旧 API OID/签名、业务数据/行类型、revision、cold 字节和原始 external TOAST 指针。新 API 在显式调用 `grant_access(...,'write')` 前保持不可用。
- 新装与升级目录一致，包含 238 个函数定义、85 个扩展列、81 个约束、13 个索引、3 个 event trigger、12 个 dump 注册和 10 组新 API ACL 定义。

## 证据

精简验证输出保存在 `docs/validation/pg-splitjson-0.5.0/`。完整 dump 和本地实验目录不纳入仓库。0.4.0 发布包未改动。测试没有使用或修改任何已有 PostgreSQL 实例。

精简报告随白名单源码包提供。发行说明列出升级步骤和附件名称。[发布说明](../RELEASE_NOTE.zh-CN.md)
