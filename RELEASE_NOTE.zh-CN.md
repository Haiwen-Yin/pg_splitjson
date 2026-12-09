# PG SplitJSON 0.5.0 发布说明

[English](RELEASE_NOTE.md) | **简体中文** · [README](README.zh-CN.md) · [API 参考](docs/api-reference.zh-CN.md)

PostgreSQL Split JSON Storage Extension（PG SplitJSON）0.5.0 新增原子批量 upsert。本版以源码形式发行，已在 PostgreSQL 18.7/Linux x86_64 上验证，采用 Apache-2.0 许可证。[许可证](LICENSE)

## 批量 upsert

- `splitjson.upsert_rows(regclass,jsonb)` 每次接受最多 1000 个不同的 bigint ID，序列化后的 JSONB 请求上限为 16 MiB。每项提供完整 `doc`，可附带 `business` 对象。
- 插入时省略的业务列使用 PostgreSQL 默认值。ID 冲突时替换文档，保留未提供的业务列。
- 接口按 ID 升序执行，并按输入顺序返回 `request_no`、`id` 和 `revision`。任一行遇到权限、RLS、类型或约束错误，整个调用回滚。
- 单行与批量 upsert 共用逐行写入逻辑，由 PostgreSQL 按实际调用者身份执行行策略。批量接口使用 ID 作为冲突目标，执行无条件的完整文档写入。[API 参考](docs/api-reference.zh-CN.md#050-批量-upsert)

## 升级

在维护窗口使用 PostgreSQL 18.7 的 `pg_config` 安装匹配的 0.5.0 文件，重新连接加载过旧共享库的会话，然后执行以下 SQL。

```sql
BEGIN;
ALTER EXTENSION pg_splitjson UPDATE TO '0.5.0';
SELECT splitjson.check_all(true);
COMMIT;
```

0.4.0 → 0.5.0 升级测试确认旧 API OID、业务行、revision、cold 值和原始 TOAST 指针均保留。通过 `splitjson.grant_access(...,'write')` 向需要使用新 API 的应用角色授权。[生产运行手册](docs/production-runbook.zh-CN.md)

## 验证

PostgreSQL 18.7 隔离环境的完整套件已通过，覆盖并发、ACL/RLS、升级、新装与升级目录对比、带索引的 cold TOAST 复用、备份恢复、在线迁移和同布局逻辑复制。文档中已有的 0.4.0 性能和内存数据对应当时的测试负载。[0.5.0 验证报告](docs/validation-050.zh-CN.md)

## 源码包

将 `pg_splitjson-0.5.0.zip` 和 `pg_splitjson-0.5.0.zip.sha256` 作为 GitHub Release 附件上传。ZIP 包含源码、安装与升级 SQL、测试及中英文文档。两个扩展模块均通过 PGXS 编译。[编译说明](README.zh-CN.md#编译和验证)
