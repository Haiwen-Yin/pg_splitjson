数组/查询改写实现前的历史快照，当前证据见[最新验证](validation.zh-CN.md)。

# PG SplitJSON 0.1.0 验证记录

[English](validation-early-010.md) | **简体中文** · [文档目录](README.zh-CN.md)

PostgreSQL Split JSON Storage Extension 的更名与三类能力增强，于 2026-10-04 08:12 UTC 在独立 PG18.6 实例通过完整验证。安装标识为 `pg_splitjson`，版本为 **0.1.0**，SQL API schema 为 `splitjson`。

原始日志位于 [validation/pg-splitjson-0.1.0](validation/pg-splitjson-0.1.0/)。早期 pgjson 原型的[验证记录](validation-prototype.md)和日志保留原样。

## 环境与隔离

- 主机 10.10.10.131，Linux x86_64，PG18.6，GCC 8.5.0，64 位。
- 独立安装：`/tmp/pg_splitjson-lab.m54zxV/pgsql`。
- 独立 PGDATA：`/tmp/pg_splitjson-lab.m54zxV/data`。
- 私有 socket：`/tmp/pg_splitjson-lab.m54zxV/runtime/socket`，端口号 65418，无 TCP 监听。
- wal_compression=off，full_page_writes=on，block_size=8192。
- 确认复制后的 pg_config lib/share 路径及真实目录均位于新实验前缀。
- 本次验证结束时，全部本轮实验实例已停止；原实例 PID 1858973 仍运行。原 `/usr/local/pgsql-18.6` 没有安装 pg_splitjson 库/控制文件，没有对原实例执行连接或控制命令。
- 实验脚本在退出和信号时只停止自身 PGDATA，停止失败会返回错误。

## 更新能力

| 验证 | 结果 |
| --- | --- |
| 基础回归 | 256 个异形文档、缺失/null、路径限制、DML、权限和回滚全部通过 |
| 批量热更新 | 多字段及重复路径最后值生效；审计触发器确认仅一次物理 UPDATE |
| 混合批量 | 按顺序处理父/子对象、冷热字段与首次创建，仅一次最终 UPDATE |
| 批量失败 | 后续非法数组路径、无效请求和超限使整批失败，无部分更新 |
| 数值增量 | 正负小数和超出 double 精度的 numeric 保持精确；缺失/非数字/非有限增量拒绝 |
| 并发增量 | 三个会话分别执行 100 次独立提交增量，最终计数 300，无丢失 |
| 并发批量 | 批量赋值和增量串行后双方结果正确 |
| MVCC | get_field/find_ids 与业务视图在旧 REPEATABLE READ 快照中保持旧值 |

证据：[semantic.log](validation/pg-splitjson-0.1.0/semantic.log)、[features.log](validation/pg-splitjson-0.1.0/features.log)、[concurrency.log](validation/pg-splitjson-0.1.0/concurrency.log)。

## 业务列和迁移

UUID、varchar typmod、numeric typmod、微秒 timestamptz、bytea、含 NULL 的 SQL 数组、带空格列名和 domain 值通过原生类型传递。普通业务列 UPDATE 保留 JSON，JSON API 更新保留所有业务值。

源表迁移保持逻辑行、额外列数据和类型参数一致，源表未被修改。自定义源 id/doc 名称可用；NULL 文档、重复 ID 使目标 DDL/复制全部回滚。普通视图 JSON UPDATE 等待业务列并发提交后，返回 40001，避免覆盖普通列。

迁移复制数据及类型，不复制约束、默认值、权限、索引、排序规则或持续同步源表，测试和文档明确这一范围。

## 查询与索引

10,000 行测试表上建立热字段 B-tree 后，`explain_find_ids` 对与 find_ids 相同的查询返回：

```text
Index Scan using query_state_idx on s_11
  Index Cond: (hot_1 = '"s_101"'::jsonb)
```

注册路径直接读取热列；非热路径等值查询结果与完整 JSONB 过滤一致。JSON null 等值查询排除缺失值，索引在热值更新后反映新结果。业务 reader 可查询，但不能创建索引或检查内部计划；无视图权限角色被拒绝。

这里的优化通过 get_field/find_ids 实现；普通 JSON 谓词自动改写仍未实现。查询索引维护会增加 WAL 并可能阻止 HOT。

## TOAST 与备份恢复

约 256 KiB 冷文档重复热更新后，原始 18 字节 external TOAST 指针和 chunk_id/chunk_seq/字节摘要保持不变。进一步验证批量、numeric 增量、建立 B-tree 后的热更新及业务列单独更新均复用冷值；修改普通 JSON 路径后指针正确改变并保留所有热值。

整库 pg_dump/pg_restore 到新数据库后验证：基础读写、批量与增量、类型化业务列、新建表、domain、源表迁移及热查询索引均有效，不依赖原关系 OID。

证据：[physical.log](validation/pg-splitjson-0.1.0/physical.log)、[restore.log](validation/pg-splitjson-0.1.0/restore.log)。编译没有警告，见 [build.log](validation/pg-splitjson-0.1.0/build.log)；实验正常停止，见 [shutdown.log](validation/pg-splitjson-0.1.0/shutdown.log)。

## WAL 对照

使用约 262186 字节 JSONB、fillfactor=70、EXTERNAL 载荷，每组前 CHECKPOINT，在单会话单事务内循环更新 counter 300 次：

| 实现 | 更新次数 | WAL 字节 | 总耗时 |
| --- | ---: | ---: | ---: |
| 原生 JSONB | 300 | 86,799,584 | 968.861 ms |
| PG SplitJSON 精确热路径 | 300 | 64,120 | 25.284 ms |

WAL 比为 1353.71，时间比为 38.32；最终逻辑文档一致。详见 [benchmark.log](validation/pg-splitjson-0.1.0/benchmark.log)。这些数字只描述此测试载荷和单会话条件，不代表生产吞吐；计时含测量语句小量开销，WAL 为实例级 LSN 差值，可能含后台记录。未测量独立提交成本、读取重组开销、不同压缩方式或长期膨胀。

## 重现

```sh
cd /root/pg-json
./scripts/test-remote.sh
```

每次运行使用全新安装与数据目录，原实例不被连接或控制。完整日志和备份保存在本地 `.lab/`，Git 仅收录小型验证日志。
