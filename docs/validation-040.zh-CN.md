# PG SplitJSON 0.4.0 验证报告

[English](validation-040.md) | **简体中文** · [基准报告](benchmark-040.zh-CN.md) · [实施契约](release-contract-040.zh-CN.md)

0.4.0 已在 PostgreSQL 18.6/Linux x86_64 验证。全部数据库工作通过 `scripts/test-remote.sh root@10.10.10.131 /usr/local/pgsql-18.6 PROFILE` 执行，从 PostgreSQL 复制到全新 `/tmp/pg_splitjson-lab.*` 前缀及私有 PGDATA/socket。没有连接或改变已有实例，没有使用本机 PostgreSQL 或 GitHub Actions。实现分支为 `feat/production-0.4.0`。

## 实验与来源

| 门禁 | 实验 | 结果 / 证据 |
| --- | --- | --- |
| 最终完整组合套件 | `KlrZjr` | `All checks passed.`；`environment.log`、`installcheck.log`、升级/语义/数组/物理/规划/并发/迁移/恢复/安全/WAL 日志 |
| 最终有界/容量/目录/索引成本补充 | `UCga5W` | `0.4.0 capability checks passed.`；`scale-environment.log`、`bounded_040.log`、`catalog_040.log`、`index_cost_040.log` |
| 正式 0.3.0 修正性能基线 | `YbPtQj` | `baseline-030-corrected-final.log`、`baseline-030-scale.log`、`baseline-030-final-environment.log` |
| 等量数据/操作内存对照 | `8ccV52` | 36 组 / 288000 次核验业务操作；`memory-benchmark.log`、环境/关闭日志 |
| 0.4.0 修正性能候选 | `ArB2iF` | `candidate-040-corrected-final.log`、`candidate-040-scale.log`、环境/关闭日志 |

精简原始证据在仓库 `docs/validation/pg-splitjson-0.4.0/`。早期实现实验 `IVO8So` 也已通过；本报告采用后续组合实验和明确列出的补充实验。开发中的失败运行不充当发行证据。0.4.0 源码包包含公开报告，不包含原始实验日志、数据库、dump 或 JSONL 导出。

## 正确性、权限与物理存储

- 新库/SQL 通过已有回归/语义、5000 操作差分、数组路由/固定槽、缺失与 JSON null、SQL NULL、业务 typmod/domain/数组及旧值整视图 DML 检查。
- 多 ID 语法/大小上限、重复 ID、顺序混合重放、无变化/缺失结果、请求顺序及旧 revision 回滚均通过。原生类型/唯一/WITH CHECK 错误回滚完整请求；RLS 隐藏行与缺失行不可区分，新 API 同时要求读取和文档更新权限。
- 反序请求客户端完成 200 次锁内增量且无丢失；审计触发器证明每变化行只有一次物理 UPDATE。拒绝 UPDATE OF cold 的触发器证明精确热批次不赋值 cold。页检查核验带复合热索引时真实 18 字节外部指针及全部保留 TOAST 分块。两个并发版本检查只有一个成功；外部原生 lock timeout 正常传播。
- 诊断不写入、不分配 revision、不取行写锁。MVCC 测试证明语句快照结果及后续建议路由变化。角色切换/撤权不泄露值或其他角色计数。129 角色实验证明 128 项 LRU、reset 旧快照及关闭统计行为；回滚后按约定保留执行计数。
- 真实 10000 行复合 B-tree、多条件匹配、有序扫描替代、prepared-plan 删除/重建失效及原生 RLS 屏障回退均通过。默认成本可能选择 Bitmap + Sort。父/叶并发计划、非法唯一性、任意 SQL 拒绝、漂移/删除、清单显式复制及恢复后登记均通过。

证据：`capabilities_040.log`、`planning_040.log`、`concurrency_040.log`、`bounded_040.log` 及已有回归/数组/安全测试。

## 升级、备份与恢复

正式 0.1.0/0.2.0 升级链和 0.3.0 → 0.4.0 事务回滚/提交均通过。旧 API OID/签名/授权、业务 descriptor、版本令牌和 cold v1/v2 字节不变。非所有者默认 ACL 不能开放私有/新 API；旧角色仅在显式刷新授权后获得新 API。新装与升级目录对照匹配：235 个函数定义、85 个扩展列定义、81 个约束、13 个索引、3 个 event trigger、12 项静态 dump 登记、9 个新 API ACL（排除测试刻意增加的应用授权和逐表动态对象）。

整库 dump/restore 通过旧版及新增复合索引/RLS/API 检查。immediate crash 回滚未提交 `update_rows`，保留已提交状态及复合登记。PITR 和物理提升保留复合写入及 RLS/分区/类型索引组合；重新开放写入前恢复/接管会轮换令牌代际。这是支持布局的恢复检查，不是跨版本物理升级证据。

证据：`upgrade.log`、`upgrade_030.log`、`upgrade_040.log`、`catalog_040.log`、`restore.log`、`restore_040.log`、`recovery.log`。

## 有界工具与生命周期故障

精确 Decimal 编码和流式比较保留大 JSON 数字、类型数组下界及 SQL/JSON null。错误 checksum 和后续导入批次重复 ID 均不留下目标关系，DDL/批次一起回滚。提前取消读取或拒绝超大行后，libpq 连接已清理并可复用。

导出补充使用 8 KiB 冷字符串，比较 200 与 2000 行。输出从 1,652,871 增为 16,524,675 字节；客户端 RSS 峰值为 16,488 和 18,020 KiB，采样导出后端 RSS 为 27,364 和 43,588 KiB，两次观察的数据库临时字节增量均为 0（work_mem=64 KiB，temp_file_limit=64 MiB）。RSS 包含共享页，采样后端峰值可能漏掉短暂分配。这是这些关系大小下的资源曲线，不是 PostgreSQL 单值内存硬上限。客户端拒绝超限前必须先收到一个原生序列化行。另有[相同数据量和操作数内存对照](memory-benchmark-040.zh-CN.md)，比较原生 JSONB 和 SplitJSON。

在线重放确实将一个源事务溢写，通过 CLI 拒绝较低字节上限，在真实溢写后注入 ENOSPC，均不留下部分目标事务。恢复空间/上限后准确重放一次，重复 advance 不重复 revision。既有崩溃测试覆盖目标提交前、提交后确认前进程退出、真实实验 PostgreSQL 崩溃、槽丢失及 unchanged TOAST 状态。两个运行器不能拥有同一任务；过期令牌不能续期，存活的过期后端在释放/断连前仍保留独占锁。成功与失败操作均释放自己的租约记录。

复制测试在每个登记设置阶段注入故障，包括原生槽创建与确认之间真实进程退出。歧义恢复必须显式认领；正常重入保留资源名，归属不匹配拒绝清理，detach 可重入。精确比较失败保留源屏障与目标 follower 保护。原生初始同步、暂停/恢复、worker 重启、分区根复制及验证接管均通过。

证据：`bounded_040.log`、`online_030.log`、`online_040.log`、`replication_030.log`、`replication_040.log`、`security_gate.log`、`wal_gate.log`。

## 测量与发行边界

修正[基准报告](benchmark-040.zh-CN.md)包含 127 组运行、中位数/范围、p95/p99、CPU/锁/RSS 采样、WAL 单位、维护与明确的退化。额外三组对照在一个事务中执行相同 1000 次增量、各重复 3 次：每变化行 WAL record 字节中位数为无查询索引 344.492、numeric 路径索引 435.548、text/numeric 复合索引加 INCLUDE id 460.298。这里使用 `pg_stat_wal.wal_bytes`，排除 LSN 段填充、包含后台 WAL，与固定时长基准属于不同负载。各组均核验 sum=1000 和 check_table。

仅覆盖 PG18.6/Linux x86_64；不声称多小时耐久、穷尽负载组合、其他 PG 小版本、ARM 或普遍 TPS/内存保证。通用 duality view 永久排除。升级/回滚、存活的过期运行器、初始快照丢失、单值分配、归属资源恢复及源屏障见[运行手册](production-runbook.zh-CN.md)。源码/包校验与历史保留记录在仓库验证目录的 README 中。
