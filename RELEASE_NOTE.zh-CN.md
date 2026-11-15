# PG SplitJSON 0.4.0 发布说明

[English](RELEASE_NOTE.md) | **简体中文** · [README](README.zh-CN.md) · [API 参考](docs/api-reference.zh-CN.md)

**PostgreSQL Split JSON Storage Extension（PG SplitJSON）0.4.0** 是面向 PostgreSQL 18.6/Linux x86_64 的源码发行版，采用 [Apache License 2.0](LICENSE)（`Apache-2.0`）。安装名为 `pg_splitjson`，API 位于 `splitjson`。

## 变更

- `update_rows` 对 0–1000 个不重复 ID 执行原子请求，每行包含 1–64 个顺序 set/increment 操作。按 ID 顺序加锁，在锁内检查可选 revision，每个变化行只写一次；过期令牌或约束错误回滚整个请求。
- 常见热写入直接传递 PostgreSQL 原生参数，保留调用者身份下的新鲜规划、ACL/RLS 及写屏障检查。现有精确热路径继续不读取或赋值 cold，没有引入持久计划/元数据缓存。
- `explain_update` 不取行写锁、不读 cold 即可诊断热路由。可选后端/角色计数最多保留 128 项，回滚后保留，不能作为提交审计。
- 结构化复合 B-tree 支持热值/业务键、collation、排序、NULLS 顺序、合适普通列 INCLUDE 及带 guard 的 numeric/boolean 表达式，提供父/叶并发计划、漂移校验、清单与恢复支持。
- JSONL 导出/导入和最终比较流式处理行并保留精确 JSON 数字；导入批次仍属于一个原子导入。WAL 重放将完整源事务溢写到有界私有文件，将目标写入与进度一起提交，再确认 WAL。绑定后端的租约和带步骤日志的复制设置支持显式恢复及归属资源清理。
- 修正 pgbench 延迟解析并采用对等索引，替代已撤回的历史百分位。[基准报告](docs/benchmark-040.zh-CN.md)记录具体负载的 WAL 收益、吞吐成本和退化，不宣称普遍提速。

[固定操作数内存对照](docs/memory-benchmark-040.zh-CN.md)在双方采用相同数据与完成操作数，同时记录热写入 PSS 降低以及非热更新/完整读取内存增加。

## 升级与兼容性

在暂停访问的维护窗口安装匹配的库/SQL，替换加载过旧代码的后端。执行 `ALTER EXTENSION pg_splitjson UPDATE TO '0.4.0';`，然后运行 `SELECT splitjson.check_all(true);`。保留正式 0.1.0 → 0.2.0 → 0.3.0 → 0.4.0 升级链。0.3.0 升级可事务回滚，保留旧 API OID/授权、业务行 descriptor、版本令牌及 cold v1/v2 字节。通过 `grant_access` 显式授予新增 API，既有角色不会自动获得新权限。cold 仍写格式 2，两种格式均可读。

快照格式 2 接受 0.3.0/0.4.0 清单；复制复合定义需显式选择 `compound_indexes`。在线布局迁移仍创建新的受管目标，不隐式复制源约束/默认值/ACL 或后续写入。同布局原生逻辑复制要求匹配版本/布局，并显式部署本地安全及 DDL。限制与故障恢复见[运行手册](docs/production-runbook.zh-CN.md)及[实施契约](docs/release-contract-040.zh-CN.md)。

## 验证与边界

全新私有 PG18.6 实验已通过回归、正式升级、权限/RLS、并发/MVCC、真实索引计划、带索引 cold TOAST 物理复用、dump/restore、快照/WAL 迁移、复制恢复、crash/PITR 及物理提升。[验证报告](docs/validation-040.zh-CN.md)列出实验与证据。测试通过 `scripts/test-remote.sh` 执行，没有连接或修改任何已有 PostgreSQL 实例。

仅验证 PG18.6/Linux x86_64。原生视图 `ON CONFLICT`、任意透明视图 DML 翻译、非 id 分区键、跨布局持续逻辑重组和多主复制不在范围内；通用 duality view 永久排除。结果大小检查发生在收到一个原生行之后，不能限制 PostgreSQL 为单个 JSON 值的分配。初始快照丢失需重建；仍存活但已过期的运行器需断连/释放后才能替换。对业务视图执行 `pg_dump -t` 不包含私有存储依赖。

白名单源码包为 `build_output/0.4.0/pg_splitjson-0.4.0.zip`，同目录提供 SHA-256 文件。不含 Git 数据、本地实验、数据库、dump、二进制、缓存或 JSONL 导出。历史安装 SQL、证据和版本包保持不变；未创建 tag、push 或上传 GitHub。
