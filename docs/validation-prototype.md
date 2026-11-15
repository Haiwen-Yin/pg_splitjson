# PG18.6 验证记录

最终代码于 2026-10-04 07:35 UTC 在 10.10.10.131 的独立实验实例通过完整验证。原始日志保存在 [validation/pg18.6](validation/pg18.6/)。

## 环境与隔离

- PostgreSQL 18.6，64 位，GCC 8.5.0，Linux x86_64。
- 独立安装：`/tmp/pgjson-lab.cqlt75/pgsql`。
- 独立 PGDATA：`/tmp/pgjson-lab.cqlt75/data`。
- 私有 socket：`/tmp/pgjson-lab.cqlt75/runtime/socket`，端口号 65418，无 TCP 监听。
- `wal_compression=off`，`full_page_writes=on`，block_size=8192。
- PG 工具链复制后确认 pg_config 的 lib/share 路径以及真实目录均位于实验前缀；编译安装没有触及原 PG 安装。
- 测试退出时实验实例已正常停止。OS 检查确认全部本次实验实例无 postmaster.pid，原实例 PID 1858973 继续运行；原 `/usr/local/pgsql-18.6` 没有安装 pgjson 库或控制文件。没有对原实例执行连接或控制命令。

## 正确性

| 验证 | 结果及证据 |
| --- | --- |
| PGXS 编译和安装 | 无编译警告；[build.log](validation/pg18.6/build.log) |
| 逻辑值语义 | 对象、数组值、根标量、JSON null、缺失、中间非对象、特殊键和 256 个异形文档往返；[semantic.log](validation/pg18.6/semantic.log) |
| 回退同步 | 首次创建、create_missing=false、删除、父对象替换、热对象子路径及普通 SQL UPDATE 同步热列 |
| 错误边界 | 重叠、重复、空路径、SQL NULL 段、过多路径/层数、数组内部路径、非法版本与占位符拒绝 |
| 事务与权限 | 热/冷更新回滚；业务视图仅显示 id/doc；reader 无内部/更新权限，writer 经 SET ROLE 与 SESSION AUTHORIZATION 可写 |
| 并发与快照 | 热+热、热+冷更新均保留双方结果，REPEATABLE READ 旧快照有效；普通视图旧值 UPDATE/DELETE 返回 40001，重试成功；[concurrency.log](validation/pg18.6/concurrency.log) |
| 物理冷值复用 | 200 次热更新后，原始 18 字节 external TOAST 指针、chunk_id、chunk_seq、分块字节摘要完全相同；普通字段更新后指针改变且热值保留；[physical.log](validation/pg18.6/physical.log) |
| 备份恢复 | 整库 pg_dump/pg_restore 到新数据库后大文档正确，关系映射、角色写入和序列继续可用；[restore.log](validation/pg18.6/restore.log) |
| 实验结束 | 正常停止；[shutdown.log](validation/pg18.6/shutdown.log) |

## WAL 与时间对照

载荷由 8192 个 MD5 十六进制串拼接，JSONB 值约 262186 字节。两组均使用 fillfactor=70、EXTERNAL 冷载荷；每组开始前 CHECKPOINT，单会话、单事务循环更新 counter 300 次。原生组使用 `UPDATE ... jsonb_set(...)`，拆分组使用 `pgjson.set_field(...)`。

| 实现 | 更新次数 | WAL 字节 | 总耗时 |
| --- | ---: | ---: | ---: |
| 原生 JSONB | 300 | 86,793,664 | 1,530.376 ms |
| pgjson 精确热路径 | 300 | 64,144 | 19.474 ms |

本实验 WAL 比为 1353.11，时间比为 78.59。两组最终逻辑 JSON 完全一致。原始 SQL 和输出见 [benchmark.sql](../tests/benchmark.sql)、[benchmark.log](validation/pg18.6/benchmark.log)。

这些数值用于验证大冷载荷没有被重写，不代表一般业务吞吐或生产容量。时间包含 PL/pgSQL/SPI 调用以及测量语句的小量开销；WAL 为隔离实例的全局 LSN 差值，可能包含后台记录。未测量每次独立提交、高并发、不同压缩方式、热字段查询索引、读取重组开销和长期膨胀。小 JSON、很大的热值或多数更新属于回退路径时，收益会不同。

## 重现

```sh
cd /root/pg-json
./scripts/test-remote.sh
```

此命令创建一个新的实验前缀，日志和实际数值会随运行变化。远端保留实验目录以便检查，本地完整日志和备份位于 `.lab/`（Git 忽略），仓库仅保存本次小型验证日志，不包含二进制或数据库文件。
