\set ON_ERROR_STOP on
CREATE EXTENSION pg_splitjson;
CREATE FUNCTION ok040(value boolean) RETURNS void LANGUAGE plpgsql AS $$ BEGIN IF value IS DISTINCT FROM true THEN RAISE EXCEPTION '0.4.0 assertion failed'; END IF; END $$;
SELECT splitjson.create_table('public.batch_docs','[["n"],["state"],["nested"]]','{"tenant":"text"}');
INSERT INTO batch_docs VALUES(1,'{"n":0,"state":"a","nested":{"x":1},"cold":"keep"}','one'),(2,'{"n":10,"state":"b"}','two');
SELECT * FROM splitjson.update_rows('batch_docs','[{"id":2,"operations":[{"op":"increment","path":["n"],"delta":2}]},{"id":1,"operations":[{"op":"set","path":["state"],"value":"c"},{"op":"increment","path":["n"]}]}]');
SELECT ok040((SELECT doc->>'n'='1' AND doc->>'state'='c' AND doc->>'cold'='keep' FROM batch_docs WHERE id=1));
SELECT ok040((SELECT doc->>'n'='12' FROM batch_docs WHERE id=2));
SELECT ok040(splitjson.explain_update('batch_docs',1,'[{"op":"increment","path":["n"]}]')->>'route'='hot-only');
SELECT ok040(splitjson.explain_update('batch_docs',1,'[{"op":"set","path":["new"],"value":null}]')->>'route'='repack');
SELECT ok040(splitjson.explain_update('batch_docs',99,'[{"op":"increment","path":["n"]}]')->>'visible'='false');
SELECT ok040((SELECT count(*)=0 FROM splitjson.update_rows('batch_docs','[]')));
SET splitjson.track_execution=on;
SELECT splitjson.reset_session_stats('batch_docs');
SELECT * FROM splitjson.update_rows('batch_docs','[{"id":1,"operations":[{"op":"increment","path":["n"]}]}]');
SELECT ok040((splitjson.session_stats('batch_docs')->>'changed_rows')::integer=1);
SELECT * FROM splitjson.update_rows('batch_docs','[{"id":1,"operations":[{"op":"increment","path":["n"]},{"op":"set","path":["new"],"value":null}]}]');
SELECT ok040((SELECT doc->>'n'='3' AND doc ? 'new' AND doc->'new'='null' FROM batch_docs WHERE id=1));
SELECT ok040((splitjson.session_stats('batch_docs')->>'repacks')::integer=1);
SELECT splitjson.check_table('batch_docs',true);
SELECT '0.4.0 initial smoke checks passed';
SELECT splitjson.create_compound_index('batch_docs','batch_compound','{"keys":[{"column":"tenant","collation":"C"},{"path":["n"],"kind":"numeric","order":"DESC","nulls":"LAST"}],"include":["id"]}');
SELECT ok040((SELECT count(*)=1 FROM splitjson._compound_indexes WHERE view_name='public.batch_docs'));
SELECT splitjson.compound_index_ddl('batch_docs','batch_concurrent','{"keys":[{"column":"id","order":"DESC"},{"path":["n"],"kind":"numeric"}],"unique":true}') \gexec
SELECT splitjson.import_rows('batch_docs','[{"id":"3","doc":{"n":1,"state":null},"business":{"tenant":"three"}}]');
SELECT ok040((SELECT count(*)=3 FROM batch_docs));
SELECT splitjson.export_manifest('batch_docs',false,'["compound_indexes"]')->'schema_plan';
SELECT splitjson.import_manifest(splitjson.export_manifest('batch_docs',false,'["compound_indexes"]'),'public.compound_copy');
SELECT ok040((SELECT count(*)=2 FROM splitjson._compound_indexes WHERE view_name='public.compound_copy'));
SELECT splitjson.check_all(true);
CREATE FUNCTION fails040(q text,s text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
    BEGIN EXECUTE q; EXCEPTION WHEN OTHERS THEN
        IF SQLSTATE=s THEN RETURN; END IF; RAISE EXCEPTION 'expected %, got %: %',s,SQLSTATE,SQLERRM;
    END; RAISE EXCEPTION 'expected error %',s;
END $$;
-- Validate the entire bounded profile before any row change.
SELECT fails040($q$SELECT splitjson.update_rows('batch_docs',NULL)$q$,'22023');
SELECT fails040($q$SELECT splitjson.update_rows('batch_docs','{}')$q$,'22023');
SELECT fails040($q$SELECT splitjson.update_rows('batch_docs','[{"id":1,"operations":[]}]')$q$,'22023');
SELECT fails040($q$SELECT splitjson.update_rows('batch_docs','[{"id":1,"operations":[{"op":"increment","path":["n"]}]},{"id":1,"operations":[{"op":"increment","path":["n"]}]}]')$q$,'22023');
SELECT fails040($q$SELECT splitjson.update_rows('batch_docs','[{"id":9223372036854775808,"operations":[{"op":"increment","path":["n"]}]}]')$q$,'22023');
SELECT fails040($q$SELECT splitjson.update_rows('batch_docs','[{"id":1,"unknown":true,"operations":[{"op":"increment","path":["n"]}]}]')$q$,'22023');
SELECT fails040($q$SELECT splitjson.explain_update('batch_docs',1,'[{"op":"set","path":["n"]}]')$q$,'22023');
SELECT fails040($q$SELECT splitjson.update_rows('batch_docs','[{"id":1,"operations":[{"op":"increment","path":["n"],"delta":null}]}]')$q$,'22023');
DO $$ DECLARE before_rows jsonb; t text; result jsonb; BEGIN
    SELECT jsonb_agg(to_jsonb(d) ORDER BY id) INTO before_rows FROM batch_docs d;
    SELECT splitjson.row_revision('batch_docs',2) INTO t;
    PERFORM splitjson.increment_field('batch_docs',2,ARRAY['n']);
    SELECT jsonb_agg(to_jsonb(d) ORDER BY id) INTO before_rows FROM batch_docs d;
    PERFORM fails040(format('SELECT splitjson.update_rows(''batch_docs'',%L::jsonb)',jsonb_build_array(
        jsonb_build_object('id',1,'operations','[{"op":"increment","path":["n"]}]'::jsonb),
        jsonb_build_object('id',2,'expected_revision',t,'operations','[{"op":"increment","path":["n"]}]'::jsonb))),'40001');
    PERFORM ok040((SELECT jsonb_agg(to_jsonb(d) ORDER BY id)=before_rows FROM batch_docs d));
    t:=splitjson.row_revision('batch_docs',1);
    SELECT to_jsonb(r) INTO result FROM splitjson.update_rows('batch_docs','[{"id":1,"operations":[{"op":"increment","path":["n"],"delta":0}]}]') r;
    PERFORM ok040(result->>'updated'='false' AND result->>'revision'=t);
    SELECT jsonb_agg(to_jsonb(r) ORDER BY request_no) INTO result FROM splitjson.update_rows('batch_docs','[{"id":3,"operations":[{"op":"increment","path":["n"],"delta":0}]},{"id":99,"operations":[{"op":"increment","path":["n"]}]},{"id":1,"operations":[{"op":"increment","path":["n"],"delta":0}]}]') r;
    PERFORM ok040(result#>>'{0,id}'='3' AND result#>>'{1,id}'='99' AND result#>'{1,revision}'='null' AND result#>>'{2,id}'='1');
END $$;
SELECT fails040($q$SELECT splitjson.update_rows('batch_docs','[{"id":1,"operations":[{"op":"increment","path":["n"]}]},{"id":2,"operations":[{"op":"set","path":["n"],"value":"bad"}]}]')$q$,'23514');
SELECT splitjson.create_compound_index('batch_docs','batch_unique_n','{"keys":[{"path":["n"],"kind":"numeric"}],"unique":true}');
CREATE TEMP TABLE before_unique AS SELECT * FROM batch_docs;
SELECT fails040($q$SELECT splitjson.update_rows('batch_docs','[{"id":1,"operations":[{"op":"set","path":["n"],"value":100}]},{"id":2,"operations":[{"op":"set","path":["n"],"value":1}]}]')$q$,'23505');
SELECT ok040(NOT EXISTS((SELECT * FROM batch_docs EXCEPT SELECT * FROM before_unique) UNION ALL (SELECT * FROM before_unique EXCEPT SELECT * FROM batch_docs)));
-- Sequential structural replay repacks once and resynchronizes fixed slots.
SELECT splitjson.create_table('public.array_batch','[["items",0,"n"],["sub"]]');
INSERT INTO array_batch VALUES(1,'{"items":[{"n":1},{"n":2}],"sub":{"n":1}}'),(2,'{}');
SELECT * FROM splitjson.update_rows('array_batch','[{"id":1,"operations":[{"op":"increment","path":["items","0","n"],"delta":2},{"op":"set","path":["items"],"value":[{"n":9}]},{"op":"increment","path":["items","0","n"]}]},{"id":2,"operations":[{"op":"set","path":["sub"],"value":null}]}]');
SELECT ok040(splitjson.get_field('array_batch',1,ARRAY['items','0','n'])='10');
SELECT ok040((SELECT doc='{"sub":null}' FROM array_batch WHERE id=2));
SELECT * FROM splitjson.update_rows('array_batch','[{"id":1,"operations":[{"op":"set","path":["sub","missing"],"value":1,"create_missing":false}]}]');
SELECT ok040((SELECT doc#>'{sub,missing}' IS NULL FROM array_batch WHERE id=1));
-- RLS, effective role, grants, no cross-role counters and advisory revisions.
CREATE ROLE batch_a; CREATE ROLE batch_b; CREATE ROLE batch_read;
SELECT splitjson.create_table('public.secure_batch','[["n"],["state"]]','{"tenant":"name"}');
INSERT INTO secure_batch VALUES(1,'{"n":1,"state":"ok"}','batch_a'),(2,'{"n":2,"state":"ok"}','batch_b'),(3,'{"n":3,"state":"ok"}','batch_a');
SELECT splitjson.enable_rls('secure_batch');
SELECT splitjson.set_policy('secure_batch','tenant','all',ARRAY['batch_a','batch_b'],'tenant=current_user','tenant=current_user',false);
SELECT splitjson.set_policy('secure_batch','state','all',ARRAY['public'],'splitjson.policy_field(''["state"]'')<>''"blocked"''::jsonb','splitjson.policy_field(''["state"]'')<>''"blocked"''::jsonb',true);
SELECT splitjson.grant_access('secure_batch','batch_a','write');
SELECT splitjson.grant_access('secure_batch','batch_b','write');
SELECT splitjson.grant_access('secure_batch','batch_read','read');
SET ROLE batch_a;
SELECT splitjson.reset_session_stats('secure_batch');
SELECT ok040((SELECT count(*)=2 AND bool_and(NOT updated AND revision IS NULL) FROM splitjson.update_rows('secure_batch','[{"id":2,"operations":[{"op":"increment","path":["n"]}]},{"id":99,"operations":[{"op":"increment","path":["n"]}]}]')));
SELECT ok040(splitjson.explain_update('secure_batch',2,'[{"op":"increment","path":["n"]}]')=splitjson.explain_update('secure_batch',99,'[{"op":"increment","path":["n"]}]'));
SELECT fails040($q$SELECT splitjson.update_rows('secure_batch','[{"id":1,"operations":[{"op":"increment","path":["n"]}]},{"id":3,"operations":[{"op":"set","path":["state"],"value":"blocked"}]}]')$q$,'42501');
SELECT ok040(splitjson.get_field('secure_batch',1,ARRAY['n'])='1');
SELECT fails040($q$SELECT splitjson._query_native('SELECT 1',NULL,NULL,NULL,true)$q$,'42501');
SELECT fails040($q$SELECT * FROM splitjson._runner_leases$q$,'42501');
SELECT fails040($q$SELECT * FROM splitjson._compound_indexes$q$,'42501');
BEGIN;
SELECT * FROM splitjson.update_rows('secure_batch','[{"id":1,"operations":[{"op":"increment","path":["n"]}]}]');
ROLLBACK;
SELECT ok040((splitjson.session_stats('secure_batch')->>'changed_rows')::integer>=1);
SELECT ok040(splitjson.get_field('secure_batch',1,ARRAY['n'])='1');
RESET ROLE;
SET ROLE batch_b;
SELECT ok040((splitjson.session_stats('secure_batch')->>'calls')::integer=0);
SELECT * FROM splitjson.update_rows('secure_batch','[{"id":2,"operations":[{"op":"increment","path":["n"]}]}]');
RESET ROLE;
SET ROLE batch_read;
SELECT fails040($q$SELECT splitjson.update_rows('secure_batch','[]')$q$,'42501');
SELECT fails040($q$SELECT splitjson.explain_update('secure_batch',1,'[{"op":"increment","path":["n"]}]')$q$,'42501');
RESET ROLE;
REVOKE SELECT ON secure_batch FROM batch_a;
SET ROLE batch_a;
SELECT fails040($q$SELECT splitjson.session_stats('secure_batch')$q$,'42501');
SELECT fails040($q$SELECT splitjson.update_rows('secure_batch','[]')$q$,'42501');
RESET ROLE;
SELECT splitjson.grant_access('secure_batch','batch_a','write');
SELECT splitjson.fence_writes('secure_batch',true);
SELECT ok040((splitjson.explain_update('secure_batch',1,'[{"op":"increment","path":["n"]}]')->>'write_blocked')::boolean);
SELECT fails040($q$SELECT splitjson.update_rows('secure_batch','[]')$q$,'25006');
SELECT splitjson.fence_writes('secure_batch',false);
-- Parent/leaf concurrent plans, uniqueness and structured input rejection.
SELECT splitjson.create_partitioned_table('public.part_batch','[["n"],["state"]]','{"label":"text"}','{"strategy":"hash","modulus":2}');
INSERT INTO part_batch VALUES(1,'{"n":1,"state":"new"}','one'),(2,'{"n":2,"state":"new"}','two');
SELECT splitjson.declare_path_type('part_batch','["n"]','numeric');
SELECT splitjson.compound_index_ddl('part_batch','part_batch_compound','{"keys":[{"column":"id"},{"path":["n"],"kind":"numeric","order":"DESC"}],"include":["label"],"unique":true}') \gexec
SELECT * FROM splitjson.update_rows('part_batch','[{"id":2,"operations":[{"op":"increment","path":["n"]}]},{"id":1,"operations":[{"op":"increment","path":["n"]}]}]');
SELECT ok040((SELECT indisvalid AND indisready FROM pg_index WHERE indexrelid='splitjson_storage.part_batch_compound'::regclass));
SELECT fails040($q$SELECT splitjson.create_compound_index('part_batch','bad_unique','{"keys":[{"path":["n"]}],"unique":true}')$q$,'22023');
SELECT fails040($q$SELECT splitjson.create_compound_index('batch_docs','bad_sql','{"keys":[{"expression":"1); DROP TABLE batch_docs; --"}]}')$q$,'22023');
SELECT fails040($q$SELECT splitjson.create_compound_index('batch_docs','bad_include','{"keys":[{"column":"id"}],"include":["doc"]}')$q$,'22023');
SELECT fails040($q$SELECT splitjson.create_compound_index('batch_docs','bad_order','{"keys":[{"column":"id","order":"ASC;SELECT 1"}]}')$q$,'22023');
SELECT fails040($q$ALTER INDEX splitjson_storage.batch_compound RENAME TO drifted_compound$q$,'55000');
-- A missing registration must be revalidated, not blindly attached to an index.
SELECT fails040($q$SELECT splitjson.register_compound_index('batch_docs','splitjson_storage.batch_compound','{"keys":[{"column":"id"}]}')$q$,'55000');
SELECT splitjson.check_all(true);
SELECT '0.4.0 profile, atomicity, RLS, diagnostics, manifest and partition assertions passed';
