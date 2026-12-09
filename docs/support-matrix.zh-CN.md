# PG SplitJSON 0.5.0 支持矩阵

[English](support-matrix.md) | **简体中文** · [文档目录](README.zh-CN.md)

0.5.0 已在 PostgreSQL 18.7/Linux x86_64 上验证。[0.5.0 验证](validation-050.zh-CN.md) · [0.4.0 历史兼容性](compatibility-pg18.7-040.zh-CN.md)

| 领域 | 已支持 / 已验证 | 边界 |
| --- | --- | --- |
| PostgreSQL | 18.7，PGXS 构建和独立回归已验证 | 不声明支持其他大版本/minor |
| 操作系统 / CPU | Linux x86_64、64 位、GCC 8.5 实验 | 其他平台需自行构建和验证 |
| 物理 HA | 崩溃恢复、WAL 归档 PITR、流复制回放和备库提升 | 要求相同 PostgreSQL minor/ABI 与扩展文件 |
| 逻辑备份 | 整库 `pg_dump -Fc`/`pg_restore` 和 JSONL 快照导入导出已验证 | 只导出视图的 `pg_dump -t` 不含私有存储依赖 |
| JSON 值 | 对象、数组、标量、JSON null；缺失与 JSON null 区分 | SQL NULL 文档/ID 拒绝 |
| 热路径 | 多级对象路径和固定非负数组下标，最多 64 路径 × 每路 64 段 | 不支持重叠、通配或任意动态槽 |
| 更新 | 专用单字段、批量、删除、增量、行令牌条件写入、upsert、JSON Patch、Merge Patch API | 不提供 JSONB 页内原地更新；结构变化回退重新拆分 |
| 查询 | 直接读取、等值/范围辅助、JSONB/text/typed B-tree、后缀提取和精确 SELECT 改写 | 动态路径、危险 cast/collation 和任意查询保留原生计划 |
| 安全 | 调用者感知的存储 RLS 生命周期、COPY、角色授权、安全屏障和私有 ACL 已验证 | 策略表达式受限，策略 DDL 由安装者执行 |
| 关系 | 业务视图对应私有 heap 或仅按 id 的 HASH/RANGE 父表，支持类型化业务列和逐叶索引 | 不支持其他分区键、子分区或视图 `ON CONFLICT` |
| 在线迁移 | 快照/WAL 运行器、unchanged-TOAST 重建、进度原子提交、崩溃/恢复、WAL 丢失检测、最终屏障和 abort | 应用流量切换由用户执行；源保留并 fenced |
| 逻辑复制 | 同布局 PG18.7/0.5.0 原生存储 publication/subscription、worker 状态、暂停/恢复和验证接管 | 不做跨布局重组、隐式 DDL/ACL/策略复制或多主 |
| API 集成 | 专用 API 契约、生产手册和成对文档 | 不提供完全 ORM 透明和通用 Oracle 风格 duality view |

所有性能数字都是特定负载证据。生产负载应自行验证延迟、WAL、锁等待、索引成本、vacuum 和膨胀。

## 0.4.0 新增能力

| 能力 | 支持范围 | 边界 |
| --- | --- | --- |
| 多 ID 原子更新 | 0–1000 个不同 ID、set/increment、版本、每变化行单写 | 请求 16 MiB，每行 64 操作/8 MiB，单关系，不插入/改 ID |
| 路由诊断 | 只读 hot-only/repack/unknown，MVCC/RLS，不读 cold | 仅供参考，回退中依赖值的检查在执行时进行 |
| 会话计数 | 默认关闭，后端/角色/视图 LRU，128 条 | 非事务尝试，无共享/持久审计 |
| 复合 B-tree | 1–8 键，id/业务/精确热路径，方向/collation，INCLUDE，并发父/叶 | 总属性 32，原生分区 UNIQUE 规则，不接受任意 SQL/部分索引/GIN |
| 有界逻辑迁移 | libpq 单行、精确数值、事务内 128 行导入批次 | 需容纳一个原生序列化行，默认行 8 MiB、SQL 批次 8 MiB |
| 有界在线重放 | 每次 peek 为 4096 变化加完整事务，客户端 1 MiB 缓冲/私有溢写 | 默认源事务 1 GiB，work_mem 4 MiB，服务器临时空间 1 GiB |
| 生命周期恢复 | 独占后端租约、登记设置、recover/detach | 不抢占仍存活的过期运行器，歧义槽需显式认领 |
| 精确接管 | 屏障/LSN/worker 停止后有序比较完整 JSON/类型值 | 同布局，比较失败保留源屏障 |

精确限制/权限见[实施契约](release-contract-040.zh-CN.md)，实验证据见[0.4.0 验证](validation-040.zh-CN.md)。更多索引和更大批次可能增加 WAL 与尾延迟，不承诺跨工作负载的固定提速。

## 0.5.0 批量 upsert

| 能力 | 支持范围 | 边界 |
| --- | --- | --- |
| `upsert_rows` | 0–1000 个不同 ID、16 MiB JSONB 请求，按 ID 写入并按输入顺序返回，权限或写入错误整批回滚 | 按 bigint ID 仲裁，替换完整文档，需显式授予写入权限 |
