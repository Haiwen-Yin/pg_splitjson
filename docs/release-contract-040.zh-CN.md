# PG SplitJSON 0.4.0 实施契约

[English](release-contract-040.md) | **简体中文** · [文档目录](README.zh-CN.md)

状态：已在 `feat/production-0.4.0` 实现，见[发行验证](validation-040.zh-CN.md)。本文冻结 0.4.0 建议之后获得授权的实施范围。目标仍为 PostgreSQL 18.6/Linux x86_64，采用 Apache 2.0。历史 SQL、日志和源码包保持冻结；保留 cold 格式 1/2 及既有公开 API 的 OID。

本版包括 P0 基准修正、常用热写入的原生 Datum 执行、多行更新、建议性诊断、有界数据工具和独占可恢复运行器生命周期，同时交付 P1 复合 B-tree。每条语句仍按捕获的调用者规划，并重新检查 ACL/RLS 和写屏障。不保留 SPI 计划或元数据缓存。升级后通过 `grant_access` 显式授予新增权限。

| API | 冻结签名 |
| --- | --- |
| 多行更新 | `splitjson.update_rows(p_table regclass,p_changes jsonb) RETURNS TABLE(request_no integer,id bigint,updated boolean,revision text)` |
| 只读路由 | `splitjson.explain_update(p_table regclass,p_id bigint,p_operations jsonb) RETURNS jsonb` |
| 会话计数 | `splitjson.session_stats(p_table regclass) RETURNS jsonb`; `splitjson.reset_session_stats(p_table regclass) RETURNS jsonb` |
| 复合索引 | `splitjson.create_compound_index(p_table regclass,p_name text,p_spec jsonb) RETURNS regclass` |
| 并发计划 | `splitjson.compound_index_ddl(p_table regclass,p_name text,p_spec jsonb) RETURNS SETOF text` |
| 登记/删除 | `splitjson.register_compound_index(p_table regclass,p_index regclass,p_spec jsonb) RETURNS void`; `splitjson.drop_compound_index(p_table regclass,p_index regclass) RETURNS void` |
| 批量导入 | `splitjson.import_rows(p_table regclass,p_rows jsonb) RETURNS bigint` |

`update_rows` 接受 0–1000 个不重复的整数 bigint ID，服务器 JSONB 文本至多 16 MiB。每个对象仅含 `id`、`operations` 和可选字符串 `expected_revision`。每组 `operations` 含 1–64 项且至多 8 MiB。set 格式为 `{"op":"set","path":["state"],"value":null,"create_missing":true}`，`create_missing` 默认 true，必须有 value。increment 格式为 `{"op":"increment","path":["n"],"delta":1}`，delta 默认 1。路径为非空字符串数组，沿用既有 JSONB 数组语义。未知键或重复 ID 报 `22023`；可见行令牌过期报 `40001`。按 ID 升序加锁，按请求顺序返回（从 1 起）。缺失/隐藏行和可见但无变化的行均返回 `updated=false`；只有可见行返回版本。整个调用原子执行。需要 SELECT 和文档 UPDATE 权限；不插入、不改 ID、不吞掉逐行错误。

`explain_update` 使用同一操作格式，需要 SELECT 和文档 UPDATE 权限。已有热槽能证明路由时返回 `hot-only`；确定必须走标准回退时返回 `repack`；缺失/隐藏行返回 `unknown`。不读 cold、不取得行写锁、不分配版本；回退操作与具体值有关的合法性需执行时判断。结果仅供参考，并发写入前可能变化。会话计数要求 SELECT，默认关闭（`splitjson.track_execution=off`），每个后端最多保留 128 个角色/视图条目并按 LRU 替换，事务回滚不撤销计数，后端退出清空。记录尝试、成功/错误调用、变化行、热/回退路由、缺失行及规划次数，不包含文档值或私有名称。它是执行诊断，不是已提交审计总数。

复合索引规格含 `keys`（1–8 项）、可选 `include` 和布尔值 `unique=false`。每个键含 `column`（`id` 或业务列），或精确登记的 `path` 与 `kind=jsonb|text|numeric|boolean`（默认 jsonb）。可选 `collation`、`order=ASC|DESC`、`nulls=FIRST|LAST` 均为结构化值。默认 NULLS 顺序遵循 PostgreSQL。INCLUDE 仅允许 id/业务列，总属性数至多 32。numeric/boolean 热路径有类型 guard。并发计划要求先声明 guard，分别输出父/叶命令。分区 UNIQUE 必须包含 id 键。不接受任意 SQL、部分谓词或非默认 opclass。manifest 显式选择 `compound_indexes`；格式 2 接受 0.3.0 与 0.4.0 输入。

工具使用 libpq 单行结果和按 ID 排序的业务视图扫描，不通过 SRF 物化整表。默认结果行上限 8 MiB（可设 1 KiB–64 MiB）；libpq 必须先接收一个原生序列化行才能拒绝超大结果，服务器渲染仍遵循 PostgreSQL 原生单值内存分配行为。排序扫描和解码遵循原生 work_mem/临时文件规则，不保留整表 Python 列表。导入批次至多 128 行/8 MiB 服务器 JSONB 文本，客户端批次目标 4 MiB。校验和导入使用同一个已打开文件描述符，两次验证 checksum，整个导入原子提交。

WAL 重放每次 peek 至多 4096 条变化加末尾完整源事务，从独立连接流式读取，服务器 work_mem 为 4 MiB、临时文件上限 1 GiB。客户端源事务默认缓冲 1 MiB 后溢写私有文件，总上限 1 GiB；更大事务失败，不部分提交目标或提前确认。任务租约默认 300 秒，以绑定后端的过期令牌结合独占会话 advisory lock。过期但仍存活的持有者必须释放/断连（或由操作员取消），其他后端才能接管；旧令牌不能续期、推进进度或确认 WAL。已完成快照后的重放可以恢复；丢失初始快照必须重建。复制设置登记资源意图和归属，提供显式孤儿恢复，不删除无关资源。接管保留屏障、最终 LSN、零 worker 和精确流式逐行比较。

迁移 CLI `start`/`advance`/`complete` 提供 `--memory-bytes`（1024–67108864）、`--spill-bytes`（内存阈值–17179869184）、`--max-row-bytes`（1024–67108864）、`--spool-dir` 和 `--lease-seconds`（1–3600），默认值如上。`start --copy-batch-rows` 接受 1–10000（默认 1000）。这些客户端配置不提高服务器解码上限。

全部数据库验证通过 `scripts/test-remote.sh` 在 `10.10.10.131` 新建私有集群完成。不涉及已有实例、本机 PostgreSQL、其他 PG 小版本、ARM、GitHub Actions、tag 或 push。其他标识/分区键、跨布局持续复制和通用视图 UPDATE 拦截留待后续。通用 duality view 永久排除。

补充平台验证：冻结 PG18.6 发行门禁之后，未改变的运行代码也通过 [PG18.7 完整套件及保留数据小版本升级检查](compatibility-pg18.7-040.zh-CN.md)。这扩展已验证小版本范围，不改变 API、存储格式或历史 PG18.6 性能证据。
