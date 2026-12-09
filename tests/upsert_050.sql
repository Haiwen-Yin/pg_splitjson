\set ON_ERROR_STOP on
SET client_min_messages=warning;
CREATE EXTENSION pg_splitjson;
CREATE FUNCTION up050_ok(value boolean) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF value IS DISTINCT FROM true THEN RAISE EXCEPTION '0.5.0 assertion failed'; END IF;
END $$;
CREATE FUNCTION up050_fails(command text,state text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        EXECUTE command;
    EXCEPTION WHEN OTHERS THEN
        IF SQLSTATE=state THEN RETURN; END IF;
        RAISE EXCEPTION 'expected %, got %: %',state,SQLSTATE,SQLERRM;
    END;
    RAISE EXCEPTION 'expected error % for %',state,command;
END $$;

SELECT splitjson.create_table('public.upsert050','[["state"]]','{"tenant":"text","amount":"numeric(12,2)","label":"text"}');
SELECT splitjson.set_business_default('upsert050','tenant','"fallback"');
SELECT splitjson.create_compound_index('upsert050','upsert050_tenant_unique',
    '{"keys":[{"column":"tenant"}],"unique":true}');
INSERT INTO upsert050(id,doc,tenant,amount,label) VALUES
    (1,'{"state":"old-1","cold":"a"}','tenant-1',10.25,'label-1'),
    (2,'{"state":"old-2","cold":"b"}','tenant-2',20.50,'label-2');

CREATE TEMP TABLE upsert050_results AS
SELECT * FROM splitjson.upsert_rows('upsert050',
    '[{"id":2,"doc":{"state":"new-2","cold":"b2"}},
      {"id":1,"doc":{"state":"new-1","cold":"a2"},"business":{"tenant":"tenant-1-new","amount":11.75}},
      {"id":3,"doc":null}]');
SELECT up050_ok((SELECT array_agg(id ORDER BY request_no)=ARRAY[2,1,3]::bigint[] FROM upsert050_results));
SELECT up050_ok((SELECT array_agg(request_no ORDER BY request_no)=ARRAY[1,2,3] FROM upsert050_results));
SELECT up050_ok((SELECT revision=splitjson.row_revision('upsert050',id) FROM upsert050_results WHERE id=1));
SELECT up050_ok((SELECT doc->>'state'='new-1' AND tenant='tenant-1-new' AND amount=11.75 AND label='label-1' FROM upsert050 WHERE id=1));
SELECT up050_ok((SELECT doc->>'state'='new-2' AND tenant='tenant-2' AND amount=20.50 AND label='label-2' FROM upsert050 WHERE id=2));
SELECT up050_ok((SELECT doc='null'::jsonb AND tenant='fallback' FROM upsert050 WHERE id=3));
SELECT up050_ok((SELECT count(*)=0 FROM splitjson.upsert_rows('upsert050','[]')));

CREATE TEMP TABLE upsert050_before AS SELECT id,doc,tenant,amount,label,splitjson.row_revision('upsert050',id) revision FROM upsert050 ORDER BY id;
SELECT up050_fails($q$SELECT * FROM splitjson.upsert_rows('upsert050',
    '[{"id":1,"doc":{"state":"bad"}},{"id":1,"doc":{"state":"duplicate"}}]')$q$,'22023');
SELECT up050_ok(NOT EXISTS((SELECT * FROM upsert050_before EXCEPT
    SELECT id,doc,tenant,amount,label,splitjson.row_revision('upsert050',id) FROM upsert050)
    UNION ALL (SELECT id,doc,tenant,amount,label,splitjson.row_revision('upsert050',id) FROM upsert050
    EXCEPT SELECT * FROM upsert050_before)));
SELECT up050_fails($q$SELECT * FROM splitjson.upsert_rows('upsert050','[{"id":9}]')$q$,'22023');
SELECT up050_fails($q$SELECT * FROM splitjson.upsert_rows('upsert050','[{"id":9,"doc":{},"unknown":true}]')$q$,'22023');
SELECT up050_fails($q$SELECT * FROM splitjson.upsert_rows('upsert050','[{"id":9,"doc":{},"business":null}]')$q$,'22023');
SELECT up050_fails($q$SELECT * FROM splitjson.upsert_rows('upsert050','[{"id":1.5,"doc":{}}]')$q$,'22023');
SELECT up050_fails($q$SELECT * FROM splitjson.upsert_rows('upsert050','[{"id":9223372036854775808,"doc":{}}]')$q$,'22023');
SELECT up050_fails($q$SELECT * FROM splitjson.upsert_rows('upsert050','[{"id":9,"doc":{},"business":{"missing":"x"}}]')$q$,'22023');
SELECT up050_fails($q$SELECT * FROM splitjson.upsert_rows('upsert050',NULL)$q$,'22023');
SELECT up050_fails($q$SELECT * FROM splitjson.upsert_rows('upsert050',
    jsonb_build_array(jsonb_build_object('id',9,'doc',repeat('x',16777216))))$q$,'22023');
SELECT up050_fails($q$SELECT * FROM splitjson.upsert_rows('upsert050',
    (SELECT jsonb_agg(jsonb_build_object('id',10000+i,'doc','{}')) FROM generate_series(1,1001)i))$q$,'22023');

SELECT up050_fails($q$SELECT * FROM splitjson.upsert_rows('upsert050',
    '[{"id":1,"doc":{"state":"temporary"},"business":{"tenant":"rollback-a"}},
      {"id":2,"doc":{"state":"temporary"},"business":{"tenant":"rollback-a"}}]')$q$,'23505');
SELECT up050_ok(NOT EXISTS((SELECT * FROM upsert050_before EXCEPT
    SELECT id,doc,tenant,amount,label,splitjson.row_revision('upsert050',id) FROM upsert050)
    UNION ALL (SELECT id,doc,tenant,amount,label,splitjson.row_revision('upsert050',id) FROM upsert050
    EXCEPT SELECT * FROM upsert050_before)));
SELECT up050_fails($q$SELECT * FROM splitjson.upsert_rows('upsert050',
    '[{"id":1,"doc":{"state":"would-change"},"business":{"amount":"not-a-number"}}]')$q$,'22P02');
SELECT up050_ok(NOT EXISTS((SELECT * FROM upsert050_before EXCEPT
    SELECT id,doc,tenant,amount,label,splitjson.row_revision('upsert050',id) FROM upsert050)
    UNION ALL (SELECT id,doc,tenant,amount,label,splitjson.row_revision('upsert050',id) FROM upsert050
    EXCEPT SELECT * FROM upsert050_before)));

CREATE ROLE upsert050_writer;
CREATE ROLE upsert050_limited;
CREATE ROLE upsert050_denied;
SELECT up050_ok(NOT EXISTS(
    SELECT 1 FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
    WHERE p.oid='splitjson.upsert_rows(regclass,jsonb)'::regprocedure AND a.grantee=0 AND a.privilege_type='EXECUTE'));
SELECT up050_ok(NOT has_function_privilege('upsert050_denied','splitjson.upsert_rows(regclass,jsonb)','EXECUTE'));
SELECT splitjson.grant_access('upsert050','upsert050_writer','write');
SELECT up050_ok(has_function_privilege('upsert050_writer','splitjson.upsert_rows(regclass,jsonb)','EXECUTE'));
GRANT USAGE ON SCHEMA public,splitjson TO upsert050_limited;
GRANT SELECT ON upsert050 TO upsert050_limited;
GRANT INSERT(id,doc),UPDATE(doc) ON upsert050 TO upsert050_limited;
GRANT INSERT(tenant),UPDATE(tenant) ON upsert050 TO upsert050_limited;
GRANT EXECUTE ON FUNCTION splitjson.upsert_rows(regclass,jsonb) TO upsert050_limited;
SET ROLE upsert050_limited;
SELECT up050_fails($q$SELECT * FROM splitjson.upsert_rows('upsert050',
    '[{"id":11,"doc":{"state":"denied"},"business":{"amount":12}}]')$q$,'42501');
SELECT * FROM splitjson.upsert_rows('upsert050',
    '[{"id":10,"doc":{"state":"limited"},"business":{"tenant":"limited"}}]');
RESET ROLE;
SELECT up050_ok(NOT EXISTS(SELECT 1 FROM upsert050 WHERE id=11));

SELECT splitjson.enable_rls('upsert050');
SELECT splitjson.set_policy('upsert050','tenant_only','all',ARRAY['upsert050_writer'],
    'tenant=current_user','tenant=current_user',false);
SET ROLE upsert050_writer;
SELECT * FROM splitjson.upsert_rows('upsert050',
    '[{"id":20,"doc":{"state":"rls-insert"},"business":{"tenant":"upsert050_writer"}}]');
SELECT up050_fails($q$SELECT * FROM splitjson.upsert_rows('upsert050',
    '[{"id":21,"doc":{"state":"valid"}},{"id":22,"doc":{"state":"blocked"},"business":{"tenant":"other"}}]')$q$,'42501');
SELECT up050_fails($q$SELECT * FROM splitjson.upsert_rows('upsert050','[{"id":2,"doc":{"state":"hidden-conflict"}}]')$q$,'42501');
SELECT * FROM splitjson.upsert_rows('upsert050',
    '[{"id":20,"doc":{"state":"visible-conflict"},"business":{"tenant":"upsert050_writer"}}]');
RESET ROLE;
SELECT up050_ok((SELECT count(*)=0 FROM upsert050 WHERE id IN (21,22)));
SELECT up050_ok((SELECT tenant='upsert050_writer' AND doc->>'state'='visible-conflict' FROM upsert050 WHERE id=20));
SELECT splitjson.check_table('upsert050',true);

SELECT splitjson.create_table('public.upsert050_fenced','[["state"]]');
SELECT splitjson.fence_writes('upsert050_fenced',true);
SELECT up050_fails($q$SELECT * FROM splitjson.upsert_rows('upsert050_fenced','[{"id":1,"doc":{}}]')$q$,'25006');
SELECT splitjson.fence_writes('upsert050_fenced',false);
SELECT * FROM splitjson.upsert_rows('upsert050_fenced','[{"id":1,"doc":{}}]');
SELECT splitjson.check_table('upsert050_fenced',true);

SELECT splitjson.create_partitioned_table('public.upsert050_part','[["state"]]','{}',
    '{"strategy":"hash","modulus":2}');
SELECT * FROM splitjson.upsert_rows('upsert050_part',
    '[{"id":2,"doc":{"state":"two"}},{"id":1,"doc":{"state":"one"}}]');
SELECT up050_ok((SELECT count(*)=2 AND bool_and(doc->>'state' IN ('one','two')) FROM upsert050_part));
SELECT '0.5.0 multi-row upsert assertions passed';
