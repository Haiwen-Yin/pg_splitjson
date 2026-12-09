# PG SplitJSON 0.5.0 开发计划

[English](development-plan-050.md) | **简体中文** · [文档目录](README.zh-CN.md)

本开发计划记录从 0.4.0 到 0.5.0 的批量 upsert 实现与验收。

## 当前进度

`upsert_rows` 已实现。定向 API、并发、安全和升级检查以及完整 PG18.7 隔离套件均通过。它接受至多 1000 个不同 id 和 16 MiB 请求，按 id 升序执行并按输入顺序返回，整批事务原子提交。0.4.0 的 API OID、revision、cold 数据和 external TOAST 指针在升级测试中保持不变。[发布说明](../RELEASE_NOTE.zh-CN.md)

## 范围

0.3.0 已有单行 `upsert_document`，0.4.0 新增的 `update_rows` 不创建缺失行。v0.5.0 新增 `upsert_rows`，让应用以一个 SQL 调用提交多行插入或替换，并获得整批原子性。

API 签名如下：

```sql
splitjson.upsert_rows(p_table regclass,p_rows jsonb)
RETURNS TABLE(request_no integer,id bigint,revision text)
```

请求由 0–1000 个不同 ID 组成，序列化 JSONB 文本最多 16 MiB。每项包含整数 `id` 和非 SQL NULL 的完整 `doc`，可选 `business` 对象。插入按 PostgreSQL 列默认值填充省略业务列；ID 冲突时替换完整文档，只更新明确提供的业务列。按 ID 升序执行，按输入顺序返回。

全部行共享一个 SQL 事务。任一行权限、RLS、类型或约束失败，之前处理的行一并回滚。重复 ID 在写入前拒绝。只按 `id` 冲突，其他唯一约束按 PostgreSQL 规则报错。该 API 沿用现有无条件 upsert 语义，不是幂等重放协议。

`grant_access(...,'write')` 显式授予新入口。默认 ACL 不对 PUBLIC 或升级前已有角色扩权。业务视图原生 `INSERT ... ON CONFLICT`、任意冲突表达式、`DO NOTHING`、跨布局持续逻辑复制和通用 duality view 不属于本提案。

此前评估的热路径在线调整已经能通过现有在线迁移创建新布局、回放 WAL 和显式切换，v0.5.0 不重复实现此项。

## 验收

- 验证空请求、最大行数/字节、畸形项、重复或越界 ID、SQL NULL 与 JSON null。
- 验证默认值、冲突时保留省略业务列、原生类型与非 ID 唯一约束。
- 验证错误行使整批回滚，包括 revision。
- 验证按 ID 排序执行与输入次序结果、并发冲突和与其他写入口混用时的锁行为。
- 验证调用者权限、RLS INSERT/UPDATE policy、follower/write fence 和最小授权。
- 验证 0.4.0 → 0.5.0 正式升级与新装等价，升级失败全回滚，旧 API OID、ACL、数据和 cold/TOAST 不变。
- 在授权远程服务器通过 `scripts/test-remote.sh` 的新私有 PG18.7 安装、PGDATA 与 socket 完成数据库测试。不得操作任何已有实例。
- 保持中英文 API、SQL、限制和错误码一致，审计干净源码包。此提案不授权 tag、push 或 GitHub 上传。

OpenSpec 变更已归档至 `openspec/changes/archive/2026-12-09-prepare-batch-upsert-050/`。
