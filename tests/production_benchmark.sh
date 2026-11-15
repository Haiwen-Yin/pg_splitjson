#!/usr/bin/env bash
# Bounded workload evidence for a fresh lab. Numbers are workload-specific.
set -Eeuo pipefail

pgbin=$1
duration=${PG_SPLITJSON_BENCH_SECONDS:-8}
clients=${PG_SPLITJSON_BENCH_CLIENTS:-4}
scale=${PG_SPLITJSON_BENCH_SCALE:-200}
repetitions=${PG_SPLITJSON_BENCH_REPETITIONS:-3}
warmup=${PG_SPLITJSON_BENCH_WARMUP:-2}
source_root=$(cd "$(dirname "$0")/.." && pwd)
cd "$source_root"
for setting in "$duration" "$clients" "$scale" "$repetitions" "$warmup"; do [[ "$setting" =~ ^[1-9][0-9]*$ ]]; done
db=splitjson_benchmark
work=$(mktemp -d /tmp/pg_splitjson-benchmark.XXXXXX)
run_as=${PG_SPLITJSON_RUN_AS:-$(id -un)}
if [[ $(id -u) = 0 ]]; then
    run_pg() {
        runuser -u "$run_as" -- env \
            PGHOST="${PGHOST-}" PGPORT="${PGPORT-}" PGUSER="$run_as" PGDATABASE="${PGDATABASE-}" \
            "$@"
    }
else
    run_pg() { "$@"; }
fi
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

psql_cmd() {
    if [[ $(id -u) = 0 ]]; then
        runuser -u "$run_as" -- env PGHOST="${PGHOST:?}" PGPORT="${PGPORT:?}" \
            PGUSER="$run_as" PGDATABASE="$db" "$pgbin/psql" -X -v ON_ERROR_STOP=1 "$@"
    else
        PGDATABASE="$db" "$pgbin/psql" -X -v ON_ERROR_STOP=1 "$@"
    fi
}
postgres_cmd() {
    if [[ $(id -u) = 0 ]]; then
        runuser -u "$run_as" -- env PGHOST="${PGHOST:?}" PGPORT="${PGPORT:?}" \
            PGUSER="$run_as" PGDATABASE=postgres "$pgbin/psql" -X -v ON_ERROR_STOP=1 "$@"
    else
        PGDATABASE=postgres "$pgbin/psql" -X -v ON_ERROR_STOP=1 "$@"
    fi
}

postgres_cmd -c "DROP DATABASE IF EXISTS $db" >/dev/null
postgres_cmd -c "CREATE DATABASE $db" >/dev/null
psql_cmd <<SQL
CREATE EXTENSION pg_splitjson;
SELECT splitjson.create_table('public.split_load','[["state"],["counter"],["items",0,"price"]]');
CREATE TABLE public.native_load (id bigint PRIMARY KEY, doc jsonb NOT NULL) WITH (fillfactor=70);
ALTER TABLE public.native_load ALTER COLUMN doc SET STORAGE EXTERNAL;
CREATE TABLE public.seed_load(id bigint,doc jsonb);
ALTER TABLE public.seed_load ALTER COLUMN doc SET STORAGE EXTERNAL;
INSERT INTO public.seed_load
SELECT g, jsonb_build_object('state',CASE WHEN g % 2=0 THEN 'ready' ELSE 'new' END,
    'counter',0,'items',jsonb_build_array(jsonb_build_object('price',g)),
    'cold_key','cold-value','payload',(SELECT string_agg(md5(g::text||':'||b::text),'') FROM generate_series(1,512) b))
FROM generate_series(1,$scale) AS g;
INSERT INTO native_load SELECT * FROM seed_load;
INSERT INTO public.split_load SELECT * FROM public.native_load;
SELECT splitjson.create_path_index('public.split_load','split_load_state_idx',ARRAY['state'],'text');
CREATE INDEX native_load_state_idx ON native_load((doc->>'state'));
SELECT jsonb_build_object('version',(SELECT extversion FROM pg_extension WHERE extname='pg_splitjson'),'rows',count(*),'logical_doc_bytes',avg(octet_length(doc::text)),'stored_doc_bytes',avg(pg_column_size(doc))) workload FROM native_load;
ANALYZE public.native_load;
ANALYZE splitjson_storage.s_1;
SQL

cat >"$work/split_hot_same.sql" <<'SQL'
SELECT splitjson.increment_field('public.split_load',1,ARRAY['counter']);
SQL
cat >"$work/native_hot_same.sql" <<'SQL'
UPDATE public.native_load SET doc=jsonb_set(doc,'{counter}',to_jsonb((doc->>'counter')::integer+1),false) WHERE id=1;
SQL
cat >"$work/split_hot_diff.sql" <<'SQL'
\set id random(1,:scale)
SELECT splitjson.increment_field('public.split_load',:id,ARRAY['counter']);
SQL
cat >"$work/native_hot_diff.sql" <<'SQL'
\set id random(1,:scale)
UPDATE public.native_load SET doc=jsonb_set(doc,'{counter}',to_jsonb((doc->>'counter')::integer+1),false) WHERE id=:id;
SQL
cat >"$work/split_indexed_read.sql" <<'SQL'
SELECT count(*) FROM public.split_load WHERE doc->>'state'='ready';
SQL
cat >"$work/native_indexed_read.sql" <<'SQL'
SELECT count(*) FROM public.native_load WHERE doc->>'state'='ready';
SQL
cat >"$work/split_cold_read.sql" <<'SQL'
SELECT count(*) FROM public.split_load WHERE doc->>'cold_key'='cold-value';
SQL
cat >"$work/native_cold_read.sql" <<'SQL'
SELECT count(*) FROM public.native_load WHERE doc->>'cold_key'='cold-value';
SQL
cat >"$work/split_mixed.sql" <<'SQL'
\set id random(1,:scale)
SELECT splitjson.increment_field('public.split_load',:id,ARRAY['counter']);
SELECT count(*) FROM public.split_load WHERE doc->>'state'='ready';
SQL
cat >"$work/native_mixed.sql" <<'SQL'
\set id random(1,:scale)
UPDATE public.native_load SET doc=jsonb_set(doc,'{counter}',to_jsonb((doc->>'counter')::integer+1),false) WHERE id=:id;
SELECT count(*) FROM public.native_load WHERE doc->>'state'='ready';
SQL
cat >"$work/split_structural.sql" <<'SQL'
\set id random(1,:scale)
SELECT splitjson.set_field('public.split_load',:id,ARRAY['cold_key'],'"changed"');
SQL
cat >"$work/native_structural.sql" <<'SQL'
\set id random(1,:scale)
UPDATE public.native_load SET doc=jsonb_set(doc,'{cold_key}','"changed"',false) WHERE id=:id;
SQL

reset_case() {
    psql_cmd <<'SQL' >/dev/null
TRUNCATE native_load,splitjson_storage.s_1;
INSERT INTO native_load SELECT * FROM seed_load;
INSERT INTO split_load SELECT * FROM seed_load;
VACUUM (ANALYZE) native_load;
VACUUM (ANALYZE) splitjson_storage.s_1;
SQL
}
run_case() {
    local name=$1 file=$2 repetition=$3 monitor_pid start_lsn end_lsn wal_bytes
    reset_case
    (cd "$work" && run_pg "$pgbin/pgbench" -n -M prepared --random-seed=42 -D scale="$scale" -c "$clients" -j "$clients" -T "$warmup" -f "$file" -h "${PGHOST:?}" -p "${PGPORT:?}" "$db") >"$work/warmup.out" 2>&1
    reset_case
    start_lsn=$(psql_cmd -Atc 'SELECT pg_current_wal_insert_lsn()')
    find "$work" -maxdepth 1 -name 'pgbench_log.*' -delete
    python3 "$source_root/scripts/benchmark_monitor.py" "${PG_SPLITJSON_LAB_DATA:?}" "$work/monitor.json" &
    monitor_pid=$!
    (cd "$work" && run_pg "$pgbin/pgbench" -n -M prepared --random-seed=42 -D scale="$scale" -c "$clients" -j "$clients" -T "$duration" \
        -f "$file" -l --sampling-rate=1 -P 2 -h "${PGHOST:?}" -p "${PGPORT:?}" "$db") >"$work/$name.out" 2>&1
    kill -TERM "$monitor_pid"; wait "$monitor_pid"
    end_lsn=$(psql_cmd -Atc 'SELECT pg_current_wal_insert_lsn()')
    wal_bytes=$(psql_cmd -Atc "SELECT pg_wal_lsn_diff('$end_lsn','$start_lsn')")
    PYTHONPATH="$source_root/scripts" python3 - "$name" "$work" "$wal_bytes" "$repetition" <<'PYMETRICS'
import json,pathlib,re,sys
from benchmark_metrics import summarize
name,raw,wal,rep=sys.argv[1:]; root=pathlib.Path(raw)
result=summarize(line for path in root.glob('pgbench_log.*') for line in path.read_text().splitlines())
output=(root/(name+'.out')).read_text()
tps=re.search(r'^tps = ([0-9.]+)',output,re.M)
# A mixed pgbench iteration sends two separate implicit transactions. Preserve
# both units so the WAL label never confuses an iteration with a SQL commit.
transactions=2 if name.endswith('_mixed') else 1
result.update(case=name,repetition=int(rep),tps=float(tps[1]) if tps else None,wal_bytes=int(wal),
              transactions_per_iteration=transactions,
              wal_per_iteration=float(wal)/result['samples'] if result['samples'] else None,
              wal_per_commit=float(wal)/(result['samples']*transactions) if result['samples'] else None)
result.update(json.loads((root/'monitor.json').read_text()))
(root/'last-metrics.json').write_text(json.dumps(result))
print(json.dumps(result,sort_keys=True))
if result['failed'] or result['skipped'] or not result['samples']: raise SystemExit('invalid benchmark completion')
PYMETRICS
    if [[ "$name" = *hot_same || "$name" = *hot_diff ]]; then
        local relation=native_load
        [[ "$name" != split_* ]] || relation=split_load
        psql_cmd -Atc "SELECT '$name committed_increment_sum='||sum((doc->>'counter')::numeric) FROM $relation;"
        local expected verified
        expected=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["samples"])' "$work/last-metrics.json")
        verified=$(psql_cmd -Atc "SELECT sum((doc->>'counter')::numeric)=$expected FROM $relation")
        [[ "$verified" = t ]] || { printf 'Committed increment check failed: %s\n' "$name" >&2; return 1; }

    fi
    psql_cmd -Atc "SELECT '$name lock_waiters='||count(*) FROM pg_stat_activity WHERE datname='$db' AND wait_event_type='Lock';"
}

export PGHOST=${PGHOST:?PGHOST must be set by lab.sh} PGPORT=${PGPORT:?PGPORT must be set by lab.sh} PGUSER="$run_as"
printf 'config duration=%s clients=%s scale=%s repetitions=%s warmup=%s seed=42 sampling=1 indexes=equivalent payload=16384_chars\n' "$duration" "$clients" "$scale" "$repetitions" "$warmup"
for repetition in $(seq 1 "$repetitions"); do
for pair in \
    split_hot_same:$work/split_hot_same.sql native_hot_same:$work/native_hot_same.sql \
    split_hot_diff:$work/split_hot_diff.sql native_hot_diff:$work/native_hot_diff.sql \
    split_indexed_read:$work/split_indexed_read.sql native_indexed_read:$work/native_indexed_read.sql \
    split_cold_read:$work/split_cold_read.sql native_cold_read:$work/native_cold_read.sql \
    split_mixed:$work/split_mixed.sql native_mixed:$work/native_mixed.sql \
    split_structural:$work/split_structural.sql native_structural:$work/native_structural.sql; do
    IFS=: read -r name file <<<"$pair"
    run_case "$name" "$file" "$repetition"
done

done
psql_cmd <<'SQL'
SELECT schemaname,funcname,calls,total_time,self_time FROM pg_stat_user_functions ORDER BY total_time DESC LIMIT 15;
VACUUM (ANALYZE) public.native_load;
VACUUM (ANALYZE) splitjson_storage.s_1;
REINDEX TABLE splitjson_storage.s_1;
SELECT splitjson.check_all(true);
SELECT splitjson.table_stats('public.split_load');
SQL
printf '%s\n' 'maintenance: VACUUM (ANALYZE), REINDEX and full check_all completed'
