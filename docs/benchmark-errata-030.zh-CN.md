# PG SplitJSON 0.3.0 基准勘误

[English](benchmark-errata-030.md) | **简体中文** · [0.4.0 建议](development-plan-040.zh-CN.md)

在 `d1b98bd` 的代码审查中发现了历史基准脚本及文档问题。以下是审查结论，不是新的测试结果。历史原始日志、OpenSpec 记录和发行压缩包保持不变。

## 发现

| 问题 | 位置 | 影响 |
| --- | --- | --- |
| 分位数读取 `fields[-1]` | `tests/production_benchmark.sh:125` | 在脚本采用的非聚合 pgbench 参数下，此列是时间戳的微秒部分，不是事务时长。旧 `p50_us`、`p95_us`、`p99_us` 不能作为延迟测量，应按文档读取第三列时长并校验记录格式。 |
| 载荷被描述为约 256 KiB | `tests/production_benchmark.sh:51`、`docs/validation.md:31` | `repeat(md5(g::text),512)` 产生 16,384 个载荷字符，JSON 封装前约 16 KiB。应报告实测逻辑/存储大小，不能将其推断为 256 KiB 工作负载。 |
| 查询索引不对等 | `tests/production_benchmark.sh:54` | 只有 SplitJSON 建立了 state 表达式 B-tree，不能据此说明等价索引条件下的查询收益。 |
| 随机 ID 忽略可配置 scale | `tests/production_benchmark.sh:66` 及其他场景文件 | scale 变化后仍只访问 ID 1–200；scale 较小时可能发生缺失行操作。 |
| 文档示例与最终精简日志不一致 | `docs/validation-030.md:16`、`docs/validation/pg-splitjson-0.3.0-final/full.log` | 最终精简日志中 `split_cold_read` TPS 为 `1201.707333`，不是示例的 `532.744291`。引用时应明确对应运行，两者均不是修正后的 0.4.0 测量。 |

## 解读与后续测量

原始日志中的 TPS 和 WAL 计数仍是对应历史运行的观测值。解析和配置问题本身不否定独立的正确性、恢复及 TOAST 原始指针/分块断言，但必须撤回旧延迟分位数、修正载荷描述、明确运行来源，不能作对等索引或通用提速结论。最终精简运行的纯热更新场景中，SplitJSON TPS 低于原生 JSONB，同时 WAL 更少；减少 WAL 本身不能证明吞吐更高。

0.4.0 应先修正解析器和负载设计，再进行测量：采用对等索引、相同/重置数据、随 scale 调整的 ID、实测载荷、预热和重复运行；报告 TPS、延迟、CPU、每次提交操作 WAL、锁、失败事务、物理 TOAST 复用及维护行为。在同一套修正后的脚本下比较 0.3.0 和候选实现。不要静默重新解释或覆盖历史原始证据。
