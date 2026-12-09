# PG SplitJSON 文档目录

[English](README.md) | **简体中文** · [项目首页](../README.zh-CN.md)

本文档描述 **PostgreSQL Split JSON Storage Extension（PG SplitJSON）0.5.0**，已在 PostgreSQL 18.7/Linux x86_64 上验证。安装名为 `pg_splitjson`，API schema 为 `splitjson`。新 cold 写入使用格式 2，格式 1 和 2 均可读，与扩展版本独立编号。

| 文档 | English | 简体中文 |
| --- | --- | --- |
| 概览、安装和快速使用 | [README](../README.md) | [使用说明](../README.zh-CN.md) |
| 0.5.0 功能、安装与兼容性 | [Release note](../RELEASE_NOTE.md) | [发布说明](../RELEASE_NOTE.zh-CN.md) |
| 短介绍和完整项目介绍 | [Introduction](introduction.md) | [项目介绍](introduction.zh-CN.md) |
| 设计背景、场景与运维 | [Design and selection](design-rationale.md) | [设计与场景指南](design-rationale.zh-CN.md) |
| 已实现数组与查询改写 | [Arrays and queries](roadmap.md) | [数组与查询](roadmap.zh-CN.md) |
| API 签名、语义和示例 | [API reference](api-reference.md) | [API 参考](api-reference.zh-CN.md) |
| 内部冷格式和占位符 | [Storage format](storage-format.md) | [存储格式](storage-format.zh-CN.md) |
| 0.4.0 发行组合证据 | [0.4.0 validation](validation-040.md) | [0.4.0 验证](validation-040.zh-CN.md) |
| PG18.7 编译与保留数据的小版本升级 | [PG18.7 compatibility](compatibility-pg18.7-040.md) | [PG18.7 兼容性](compatibility-pg18.7-040.zh-CN.md) |
| 修正后的基线与候选性能 | [0.4.0 benchmarks](benchmark-040.md) | [0.4.0 基准](benchmark-040.zh-CN.md) |
| 等量数据/固定操作数的原生对照 | [Memory comparison](memory-benchmark-040.md) | [内存对照](memory-benchmark-040.zh-CN.md) |
| 0.4.0 冻结 profile 与资源限制 | [Implementation contract](release-contract-040.md) | [实施契约](release-contract-040.zh-CN.md) |
| 0.3.0 正确性与能力证据 | [0.3.0 validation](validation-030.md) | [0.3.0 验证](validation-030.zh-CN.md) |
| 正确性、隔离和性能证据 | [Validation](validation.md) | [验证报告](validation.zh-CN.md) |
| 版本记录与原型迁移 | [Changelog](../CHANGELOG.md) | [更新记录](../CHANGELOG.zh-CN.md) |
| 生产部署与恢复 | [Runbook](production-runbook.md) | [生产运行手册](production-runbook.zh-CN.md) |
| 0.3.0 技术门禁 | [Technical gates](security-wal-gates-030.md) | [技术门禁](security-wal-gates-030.zh-CN.md) |
| 已测平台与排除项 | [Support matrix](support-matrix.md) | [支持矩阵](support-matrix.zh-CN.md) |
| 0.3.0 实施范围与进度 | [Development plan](development-plan-030.md) | [开发计划](development-plan-030.zh-CN.md) |
| 0.4.0 开发决策 | [Development proposal](development-plan-040.md) | [开发建议](development-plan-040.zh-CN.md) |
| 0.5.0 开发提案 | [Development proposal](development-plan-050.md) | [开发计划](development-plan-050.zh-CN.md) |
| 0.5.0 发行验证 | [Validation](validation-050.md) | [验证报告](validation-050.zh-CN.md) |
| 历史基准修正 | [Benchmark corrections](benchmark-errata-030.md) | [基准勘误](benchmark-errata-030.zh-CN.md) |

安装和体验从 README 开始。存储模型与热路径选择查阅设计指南，集成细节查阅 API 参考，对外描述使用项目介绍，实现细节与证据查阅存储格式和验证报告。

## 文档维护

- 同一变更同时更新英文 `*.md` 和简体中文 `*.zh-CN.md`，保持相同结构，每页链接到另一种语言版本。
- 产品名、版本、API 签名与默认值、可执行示例、限制、错误码和验证数字保持一致。SQL 注释和解释文字可以翻译，示例数据和操作应相同。
- 以[安装 SQL](../sql/pg_splitjson--0.5.0.sql)为 API 声明依据，以[原始验证日志](validation/pg-splitjson-0.5.0/)为证据来源。不把特定载荷的测试数字描述为通用性能承诺。
- 提交前检查相对链接、成对示例及 `git diff --check`。纯文档变更无需重新执行 PG 实验；实现变更遵循 [AGENTS.md](../AGENTS.md)。
- OpenSpec 规划材料使用中文，结构标题保留英文。纯文档变更可使用 `skip_specs: true`；行为/API 变更需要对应规范和验证。

## 历史材料

[原型验证报告](validation-prototype.md)和[原型日志](validation/pg18.6/)保留原始语言及 `pgjson` 身份。[OpenSpec 规范与归档](../openspec/)保留中文规划语言。这些是历史证据。发布说明、API 参考和验证报告描述 0.5.0。标有 0.4.0 的报告记录该版实测。

[0.3.0 实施指南](capabilities-030.zh-CN.md)：已验证 API、在线迁移和原生逻辑复制。

[0.4.0 实施契约](release-contract-040.zh-CN.md)：冻结 API、请求 profile、权限与资源边界。

OpenSpec、AGENTS.md 及原始验证日志属于仓库证据，不进入干净源码包。查看这些记录需使用仓库检出；源码包包含成对公开报告及其记录结果。
