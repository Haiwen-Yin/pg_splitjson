# PG SplitJSON 0.3.0 开发与发布计划

[English](development-plan-030.md) | **简体中文** · [文档目录](README.zh-CN.md)

**状态：实施与 PG18.6 验收门禁已完成。** PostgreSQL Split JSON Storage Extension（PG SplitJSON）、`pg_splitjson` 0.3.0 已可在已测试的 PG18.6/Linux x86_64 目标上生成干净源码包。正式 0.1.0 安装脚本、历史证据和 0.2.0 源码包保持冻结。活动 OpenSpec 变更作为实施记录保留，评审后再归档。

## 已交付范围

| 能力 | 已交付行为 | 明确边界 |
| --- | --- | --- |
| 受管 RLS | 原生存储策略覆盖业务视图、COPY 和读写 API，并按调用者身份执行 | 策略只使用批准的 id/业务/热值；拒绝 cold/doc、子查询和用户函数 |
| 分区存储 | 仅按 id 的 HASH/RANGE 父表、叶生命周期、索引、裁剪和恢复 | 不支持子分区、foreign 叶、其他分区键或 UNION 路由视图 |
| 热布局迁移 | 快照/WAL 模式、原布局状态、重放原子性、恢复/abort 和最终屏障 | 源保持不变，流量切换由用户执行 |
| 同布局逻辑复制 | 清单、相同私有存储名、原生 publication/subscription、状态、暂停/恢复和接管 | 要求 PG18.6/0.3.0 同布局；不隐式复制 DDL/ACL/策略，不做跨布局重组或多主 |
| 专用 upsert / Patch | 原生原子 upsert、行令牌条件写入、RFC 6902 与 RFC 7396 配置集 | 业务视图 `ON CONFLICT` 仍不支持 |
| 查询与索引 | 类型 guard、collation B-tree、范围/后缀提取和精确 SELECT 改写 | 不安全/动态谓词保留原生计划 |
| 关系可移植工具 | 快照清单/行、声明式 schema 计划和事务 JSONL CLI | 人工依赖与角色映射显式处理，不执行任意 SQL |
| 恢复 | pg_dump/restore、崩溃、PITR、物理提升和逻辑接代际初始化 | 物理目标仅支持 PG18.6 同 minor/ABI |

所有实验经 [scripts/test-remote.sh](../scripts/test-remote.sh) 在 `10.10.10.131` 运行；它把 `/usr/local/pgsql-18.6` 复制到新的 `/tmp/pg_splitjson-lab.*` 前缀，使用私有 PGDATA/socket 和辅助订阅集群。不会访问现有实例。本次请求不要求 GitHub Actions、其他 PG18 minor 或 ARM。

## 验收与发布纪律

最终完整 lab、在线迁移 lab 和双集群复制 lab 汇总在[validation-030](validation-030.zh-CN.md)。任务清单记录每个 OpenSpec 场景及证据。打包前必须通过 `openspec validate prepare-extension-capabilities-030 --strict --no-interactive`、SQL 生成检查、`git diff --check`、Python 语法检查和显式发行文件审计。0.2.0 压缩包和 SHA-256 不重新生成。本次不创建 tag、推送或 GitHub Release。

## 排除行为

不包含 PostgreSQL 内核修改、原生隐藏列、JSONB 页内原地更新、任意视图 DML 透明翻译、原生视图 `ON CONFLICT`、完全 ORM 透明和通用 Oracle 风格 duality view。通用 duality view 不属于项目范围，也不作为未来里程碑。

动态通配物理槽（`items[*].price`）、数组到子表映射、元素独立锁、UUID/复合标识、重叠热路径、超过 64 路径/段/业务列的上限、任意动态查询类型/连接、跨大版本物理迁移和跨布局自动逻辑复制不支持。保留缺失槽和数组结构变化的既有回退语义。

## 源码包

`build_output/0.3.0/pg_splitjson-0.3.0.zip` 及 `.sha256` 只包含显式源码、SQL、测试、脚本和成对公共文档，不含 Git、本地 lab、数据库文件、dump、生成二进制或 JSONL 导出。保留的 0.2.0 包保持不变。
