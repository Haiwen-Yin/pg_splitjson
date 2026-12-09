\set ON_ERROR_STOP on
CREATE EXTENSION pageinspect;
CREATE ROLE upgrade050_writer;
CREATE ROLE upgrade050_defaults;
CREATE EXTENSION pg_splitjson VERSION '0.4.0';
CREATE FUNCTION up050_upgrade_ok(value boolean) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF value IS DISTINCT FROM true THEN RAISE EXCEPTION '0.5.0 upgrade assertion failed'; END IF;
END $$;
SELECT splitjson.create_table('public.upgrade050','[["state"]]','{"typed":"numeric(12,2)"}');
INSERT INTO upgrade050 VALUES
    (1,jsonb_build_object('state','before','body',repeat(md5('upgrade050'),8192)),10.25),
    (2,'{"state":"before","body":"b"}',20.50);
SELECT splitjson.grant_access('upgrade050','upgrade050_writer','write');
CREATE FUNCTION up050_cold_pointer(p_table regclass,p_id bigint) RETURNS bytea LANGUAGE plpgsql AS $$
DECLARE tuple_id text; block_num bigint; item_num integer; pointer bytea;
BEGIN
    EXECUTE format('SELECT ctid::text FROM %s WHERE id=$1',p_table) INTO tuple_id USING p_id;
    block_num:=split_part(trim(both '()' FROM tuple_id),',',1)::bigint;
    item_num:=split_part(trim(both '()' FROM tuple_id),',',2)::integer;
    SELECT t_attrs[2] INTO pointer
    FROM heap_page_item_attrs(get_raw_page(p_table::text,block_num),p_table,false)
    WHERE lp=item_num;
    RETURN pointer;
END $$;
CREATE TEMP TABLE upgrade050_before AS SELECT id,doc,typed,splitjson.row_revision('upgrade050',id) revision FROM upgrade050;
CREATE TEMP TABLE upgrade050_api_oids AS
    SELECT oid,oid::regprocedure::text signature,prorettype,proargtypes::text args
    FROM pg_proc WHERE pronamespace='splitjson'::regnamespace AND left(proname,1)<>'_';
CREATE TEMP TABLE upgrade050_cold AS SELECT id,cold::text,row_revision FROM splitjson_storage.s_1;
CREATE TEMP TABLE upgrade050_pointers AS
    SELECT id,up050_cold_pointer('splitjson_storage.s_1',id) pointer FROM splitjson_storage.s_1 ORDER BY id;
ALTER DEFAULT PRIVILEGES GRANT EXECUTE ON FUNCTIONS TO upgrade050_defaults;
BEGIN;
ALTER EXTENSION pg_splitjson UPDATE TO '0.5.0';
SELECT up050_upgrade_ok((SELECT extversion='0.5.0' FROM pg_extension WHERE extname='pg_splitjson'));
SELECT up050_upgrade_ok(to_regprocedure('splitjson.upsert_rows(regclass,jsonb)') IS NOT NULL);
ROLLBACK;
SELECT up050_upgrade_ok((SELECT extversion='0.4.0' FROM pg_extension WHERE extname='pg_splitjson'));
SELECT up050_upgrade_ok(to_regprocedure('splitjson.upsert_rows(regclass,jsonb)') IS NULL);
ALTER EXTENSION pg_splitjson UPDATE TO '0.5.0';
SELECT up050_upgrade_ok(NOT EXISTS(
    SELECT 1 FROM upgrade050_api_oids b LEFT JOIN pg_proc p ON p.oid=b.oid
    WHERE p.oid IS NULL OR p.oid::regprocedure::text<>b.signature OR
          p.prorettype<>b.prorettype OR p.proargtypes::text<>b.args));
SELECT up050_upgrade_ok(NOT EXISTS((SELECT * FROM upgrade050_before EXCEPT
    SELECT id,doc,typed,splitjson.row_revision('upgrade050',id) FROM upgrade050)
    UNION ALL (SELECT id,doc,typed,splitjson.row_revision('upgrade050',id) FROM upgrade050
    EXCEPT SELECT * FROM upgrade050_before)));
SELECT up050_upgrade_ok(NOT EXISTS((SELECT * FROM upgrade050_cold EXCEPT
    SELECT id,cold::text,row_revision FROM splitjson_storage.s_1)
    UNION ALL (SELECT id,cold::text,row_revision FROM splitjson_storage.s_1
    EXCEPT SELECT * FROM upgrade050_cold)));
SELECT up050_upgrade_ok(NOT EXISTS((SELECT * FROM upgrade050_pointers EXCEPT
    SELECT id,up050_cold_pointer('splitjson_storage.s_1',id) FROM splitjson_storage.s_1)
    UNION ALL (SELECT id,up050_cold_pointer('splitjson_storage.s_1',id) FROM splitjson_storage.s_1
    EXCEPT SELECT * FROM upgrade050_pointers)));
SELECT up050_upgrade_ok(NOT has_function_privilege('upgrade050_defaults','splitjson.upsert_rows(regclass,jsonb)','EXECUTE'));
SELECT up050_upgrade_ok(NOT has_function_privilege('upgrade050_writer','splitjson.upsert_rows(regclass,jsonb)','EXECUTE'));
SELECT splitjson.grant_access('upgrade050','upgrade050_writer','write');
SET ROLE upgrade050_writer;
SELECT * FROM splitjson.upsert_rows('upgrade050','[{"id":2,"doc":{"state":"after"}},{"id":1,"doc":{"state":"after"}}]');
RESET ROLE;
SELECT up050_upgrade_ok((SELECT bool_and(doc->>'state'='after') FROM upgrade050));
SELECT splitjson.check_all(true);
ALTER DEFAULT PRIVILEGES REVOKE EXECUTE ON FUNCTIONS FROM upgrade050_defaults;
SELECT '0.4.0 -> 0.5.0 transactional upgrade preserves old API OIDs, cold data and ACLs';
