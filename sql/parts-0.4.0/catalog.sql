-- PG SplitJSON 0.4.0 catalog; Apache-2.0.
ALTER EVENT TRIGGER splitjson_ddl_end DISABLE;
ALTER EVENT TRIGGER splitjson_sql_drop DISABLE;

CREATE FUNCTION splitjson._query_native(text,bigint,jsonb[],jsonb,boolean) RETURNS SETOF record
AS 'MODULE_PATHNAME','pg_splitjson_query_native' LANGUAGE C VOLATILE;
CREATE FUNCTION splitjson._record(text,bigint DEFAULT 1) RETURNS void
AS 'MODULE_PATHNAME','pg_splitjson_record' LANGUAGE C VOLATILE;
CREATE FUNCTION splitjson._session_stats(regclass,boolean) RETURNS jsonb
AS 'MODULE_PATHNAME','pg_splitjson_session_stats' LANGUAGE C VOLATILE;

CREATE TABLE splitjson._compound_indexes (
    view_name text NOT NULL REFERENCES splitjson._tables(view_name) ON DELETE CASCADE ON UPDATE CASCADE,
    index_name text PRIMARY KEY,spec jsonb NOT NULL,definition text NOT NULL);
SELECT pg_extension_config_dump('splitjson._compound_indexes','');
CREATE TABLE splitjson._runner_leases (
    task text PRIMARY KEY,token text NOT NULL,backend_pid integer NOT NULL,expires timestamptz NOT NULL);
-- Leases describe live backend ownership; they deliberately are not dumped.

CREATE FUNCTION splitjson._compound_index_match(regclass,regclass,text[],text[],integer[],boolean) RETURNS boolean
AS 'MODULE_PATHNAME','pg_splitjson_compound_index_match' LANGUAGE C STRICT;
