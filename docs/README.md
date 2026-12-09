# PG SplitJSON documentation

**English** | [简体中文](README.zh-CN.md) · [Project home](../README.md)

Documentation for **PostgreSQL Split JSON Storage Extension (PG SplitJSON) 0.5.0**, verified on PostgreSQL 18.7/Linux x86_64. Install `pg_splitjson`; call APIs in `splitjson`. New cold writes use format 2; formats 1 and 2 are readable, independent of the extension version.

| Document | English | 简体中文 |
| --- | --- | --- |
| Overview, installation and quick start | [README](../README.md) | [使用说明](../README.zh-CN.md) |
| 0.5.0 features, installation and compatibility | [Release note](../RELEASE_NOTE.md) | [发布说明](../RELEASE_NOTE.zh-CN.md) |
| Short and full project introductions | [Introduction](introduction.md) | [项目介绍](introduction.zh-CN.md) |
| Design background, workloads and operations | [Design and selection](design-rationale.md) | [设计与场景指南](design-rationale.zh-CN.md) |
| Implemented arrays and query rewriting | [Arrays and queries](roadmap.md) | [数组与查询](roadmap.zh-CN.md) |
| API signatures, semantics and examples | [API reference](api-reference.md) | [API 参考](api-reference.zh-CN.md) |
| Internal cold format and placeholders | [Storage format](storage-format.md) | [存储格式](storage-format.zh-CN.md) |
| 0.4.0 integrated release evidence | [0.4.0 validation](validation-040.md) | [0.4.0 验证](validation-040.zh-CN.md) |
| PG18.7 build and retained-data minor upgrade | [PG18.7 compatibility](compatibility-pg18.7-040.md) | [PG18.7 兼容性](compatibility-pg18.7-040.zh-CN.md) |
| Corrected baseline/candidate performance | [0.4.0 benchmarks](benchmark-040.md) | [0.4.0 基准](benchmark-040.zh-CN.md) |
| Equal-data / fixed-operation native comparison | [Memory comparison](memory-benchmark-040.md) | [内存对照](memory-benchmark-040.zh-CN.md) |
| Frozen 0.4.0 profiles and resource limits | [Implementation contract](release-contract-040.md) | [实施契约](release-contract-040.zh-CN.md) |
| 0.3.0 correctness and capability evidence | [0.3.0 validation](validation-030.md) | [0.3.0 验证](validation-030.zh-CN.md) |
| Correctness, isolation and benchmark evidence | [Validation](validation.md) | [验证报告](validation.zh-CN.md) |
| Version history and prototype migration | [Changelog](../CHANGELOG.md) | [更新记录](../CHANGELOG.zh-CN.md) |
| Production deployment and recovery | [Runbook](production-runbook.md) | [生产运行手册](production-runbook.zh-CN.md) |
| 0.3.0 technical gates | [Technical gates](security-wal-gates-030.md) | [技术门禁](security-wal-gates-030.zh-CN.md) |
| Tested platforms and exclusions | [Support matrix](support-matrix.md) | [支持矩阵](support-matrix.zh-CN.md) |
| 0.3.0 implementation scope and progress | [Development plan](development-plan-030.md) | [开发计划](development-plan-030.zh-CN.md) |
| 0.4.0 development decisions | [Development proposal](development-plan-040.md) | [开发建议](development-plan-040.zh-CN.md) |
| 0.5.0 development proposal | [Development proposal](development-plan-050.md) | [开发计划](development-plan-050.zh-CN.md) |
| 0.5.0 release validation | [Validation](validation-050.md) | [验证报告](validation-050.zh-CN.md) |
| Historical benchmark corrections | [Benchmark corrections](benchmark-errata-030.md) | [基准勘误](benchmark-errata-030.zh-CN.md) |

Start with the README to install and try the extension. Use the design guide to choose a storage model and hot paths, the API reference for integration details, the introduction for project descriptions, and the storage/validation documents for implementation and evidence.

## Documentation maintenance

- Update the English `*.md` and Simplified Chinese `*.zh-CN.md` files together in the same change. Keep the same structure and link each page to its counterpart.
- Keep product names, versions, API signatures/defaults, executable examples, limits, error codes and validation numbers equivalent. SQL comments and explanatory prose may be translated; example data and operations should match.
- Treat [the installation SQL](../sql/pg_splitjson--0.5.0.sql) as the API declaration source and [raw validation logs](validation/pg-splitjson-0.5.0/) as the evidence source. Do not turn a measured workload into a general performance promise.
- Check relative links, paired examples and `git diff --check` before committing. Documentation-only changes do not need a new PostgreSQL experiment; implementation changes follow [AGENTS.md](../AGENTS.md).
- Use Chinese for OpenSpec planning artifacts and keep their structural headings in English. Documentation-only changes may use `skip_specs: true`; behavior/API changes require corresponding specs and validation.

## Historical material

The [original prototype report](validation-prototype.md) and [prototype logs](validation/pg18.6/) retain their original language and `pgjson` identity. [OpenSpec specs and archives](../openspec/) retain their Chinese planning language. These records are historical evidence. The release notes, API reference and validation report describe 0.5.0. The versioned 0.4.0 reports document that release.

[0.3.0 implementation guide](capabilities-030.md): verified APIs, online migration and native logical replication.

[0.4.0 implementation contract](release-contract-040.md): frozen APIs, request profiles, permissions and resource boundaries.

OpenSpec, AGENTS.md and raw validation logs are repository evidence, excluded from the clean source archive. References to those records require the repository checkout; the archive includes the paired public reports and their recorded results.
