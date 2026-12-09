#!/usr/bin/env bash
# Switch only this fresh lab from PG18.6 to a copied PG18.7 installation.
set -Eeuo pipefail
lab=${PG_SPLITJSON_LAB_ROOT:?}
pgbin=${PG_SPLITJSON_LAB_BIN:?}
data=${PG_SPLITJSON_LAB_DATA:?}
run_as=${PG_SPLITJSON_RUN_AS:?}
next_source=$1
[[ "$lab" =~ ^/tmp/pg_splitjson-lab\.[a-zA-Z0-9]+$ && ! -L "$lab" ]]
[[ "$pgbin" = "$lab/pgsql/bin" && "$data" = "$lab/data" && ! -L "$data" ]]
[[ "$PGHOST" = "$lab/runtime/socket" && "$PGPORT" = 65418 ]]
[[ "$next_source" = /* && $("$pgbin/pg_config" --version) = 'PostgreSQL 18.6' ]]
[[ $("$next_source/bin/pg_config" --version) = 'PostgreSQL 18.7' ]]
run_pg() { if [[ $(id -u) = 0 ]]; then runuser -u "$run_as" -- "$@"; else "$@"; fi; }
prepare_next="$lab/next-pgsql"
mkdir "$prepare_next"
cp -a "$next_source"/. "$prepare_next"/
[[ $("$prepare_next/bin/pg_config" --pkglibdir) = "$prepare_next/lib" ]]
[[ $("$prepare_next/bin/pg_config" --sharedir) = "$prepare_next/share" ]]
[[ $(readlink -f "$prepare_next/lib") = "$prepare_next/lib" ]]
[[ $(readlink -f "$prepare_next/share/extension") = "$prepare_next/share/extension" ]]
for name in pg_splitjson.so pg_splitjson_decode.so; do
    cp "$lab/pgsql/lib/$name" "$prepare_next/lib/$name"
done
cp "$lab/pgsql/share/extension/pg_splitjson.control" "$prepare_next/share/extension/"
cp "$lab/pgsql/share/extension/pg_splitjson--"*.sql "$prepare_next/share/extension/"
printf '%s\n' '--- PG18.6 seed with PG18.6-built pg_splitjson 0.4.0 libraries ---'
sha256sum "$lab/pgsql/lib/pg_splitjson.so" "$lab/pgsql/lib/pg_splitjson_decode.so"
run_pg env PG_SPLITJSON_LIBPQ="$lab/pgsql/lib/libpq.so" python3 "$lab/source/tests/minor_upgrade_040.py" prepare
run_pg "$pgbin/pg_ctl" -D "$data" -m fast -t 30 -w stop
mv "$lab/pgsql" "$lab/pgsql-18.6"
mv "$prepare_next" "$lab/pgsql"
[[ $("$pgbin/pg_config" --pkglibdir) = "$lab/pgsql/lib" ]]
[[ $("$pgbin/pg_config" --sharedir) = "$lab/pgsql/share" ]]
run_pg "$pgbin/pg_ctl" -D "$data" -l "$lab/runtime/minor-18.7.log" \
    -o "-k $lab/runtime/socket -p 65418 -c listen_addresses='' -c session_preload_libraries=pg_splitjson" -w start
printf '%s\n' '--- Same PGDATA on PG18.7; unchanged PG18.6-built extension libraries ---'
sha256sum "$lab/pgsql/lib/pg_splitjson.so" "$lab/pgsql/lib/pg_splitjson_decode.so"
run_pg env PG_SPLITJSON_LIBPQ="$lab/pgsql/lib/libpq.so" python3 "$lab/source/tests/minor_upgrade_040.py" verify
