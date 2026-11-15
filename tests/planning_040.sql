\set ON_ERROR_STOP on
CREATE FUNCTION plan040(q text) RETURNS jsonb LANGUAGE plpgsql AS $$ DECLARE p jsonb; BEGIN EXECUTE 'EXPLAIN (FORMAT JSON,COSTS OFF) '||q INTO p; RETURN p; END $$;
SELECT splitjson.create_table('public.plan_batch','[["n"],["s"]]','{"tenant":"text","label":"text"}');
INSERT INTO plan_batch(id,doc,tenant,label) SELECT i,jsonb_build_object('n',i,'s',i%4), 't'||(i%10), 'label' FROM generate_series(1,10000)i;
INSERT INTO plan_batch(id,doc,tenant,label) VALUES(10001,'{"n":null,"s":null}','tnull','sql'),(10002,'{}',NULL,NULL);
SELECT splitjson.create_compound_index('plan_batch','plan_batch_multi','{"keys":[{"column":"tenant","collation":"C"},{"path":["n"],"kind":"numeric","order":"DESC","nulls":"LAST"}],"include":["id","label"]}');
SELECT storage_name AS plan_batch_store FROM splitjson._tables WHERE view_name='public.plan_batch' \gset
ANALYZE :plan_batch_store;
SELECT plan040($q$SELECT id,label FROM plan_batch WHERE tenant COLLATE "C"='t1' AND (doc->>'n')::numeric>9900 ORDER BY (doc->>'n')::numeric DESC NULLS LAST LIMIT 5$q$);
SELECT ok040(plan040($q$SELECT id,label FROM plan_batch WHERE tenant COLLATE "C"='t1' AND (doc->>'n')::numeric>9900 ORDER BY (doc->>'n')::numeric DESC NULLS LAST LIMIT 5$q$)::text LIKE '%plan_batch_multi%');
-- Cost-based default choices may use a bitmap plus Sort. Verify that a real
-- ordered B-tree alternative exists with bitmap scans explicitly disabled.
SET enable_bitmapscan=off;
SELECT plan040($q$SELECT id,label FROM plan_batch WHERE tenant COLLATE "C"='t1' AND (doc->>'n')::numeric>9900 ORDER BY (doc->>'n')::numeric DESC NULLS LAST LIMIT 5$q$);
SELECT ok040(plan040($q$SELECT id,label FROM plan_batch WHERE tenant COLLATE "C"='t1' AND (doc->>'n')::numeric>9900 ORDER BY (doc->>'n')::numeric DESC NULLS LAST LIMIT 5$q$)::text NOT LIKE '%Sort%');
RESET enable_bitmapscan;
SELECT id,(doc->>'n')::numeric n FROM plan_batch WHERE tenant COLLATE "C"='t1' AND (doc->>'n')::numeric>9900 ORDER BY (doc->>'n')::numeric DESC NULLS LAST LIMIT 5;
SELECT ok040((SELECT array_agg(id ORDER BY n DESC)=ARRAY[9991,9981,9971,9961,9951]::bigint[] FROM (SELECT id,(doc->>'n')::numeric n FROM plan_batch WHERE tenant COLLATE "C"='t1' AND (doc->>'n')::numeric>9900 ORDER BY (doc->>'n')::numeric DESC NULLS LAST LIMIT 5)d));
PREPARE compound_prepared(numeric) AS SELECT id FROM plan_batch WHERE tenant COLLATE "C"='t1' AND (doc->>'n')::numeric>$1 ORDER BY (doc->>'n')::numeric DESC NULLS LAST LIMIT 2;
EXECUTE compound_prepared(9980);
SELECT splitjson.drop_compound_index('plan_batch','splitjson_storage.plan_batch_multi');
EXECUTE compound_prepared(9980);
SELECT splitjson.compound_index_ddl('plan_batch','plan_batch_recreated','{"keys":[{"column":"tenant","collation":"C"},{"path":["n"],"kind":"numeric","order":"DESC","nulls":"LAST"}],"include":["id","label"]}') \gexec
EXECUTE compound_prepared(9980);
SELECT ok040(plan040($q$SELECT id FROM plan_batch WHERE tenant COLLATE "C"='t1' AND (doc->>'n')::numeric>9900$q$)::text LIKE '%plan_batch_recreated%');
DROP INDEX splitjson_storage.plan_batch_recreated;
SELECT ok040(NOT EXISTS(SELECT 1 FROM splitjson._compound_indexes WHERE view_name='public.plan_batch'));
SELECT splitjson.create_compound_index('plan_batch','plan_batch_restore','{"keys":[{"column":"tenant","collation":"C"},{"path":["n"],"kind":"numeric","order":"DESC","nulls":"LAST"}],"include":["id","label"]}');
-- RLS callers retain the native barrier fallback, including prepared role changes.
SELECT splitjson.grant_access('plan_batch','batch_a','read');
SELECT splitjson.enable_rls('plan_batch');
SELECT splitjson.set_policy('plan_batch','limited','select',ARRAY['batch_a'],'tenant=''t1''',NULL,false);
SET ROLE batch_a;
EXECUTE compound_prepared(9980);
SELECT ok040((SELECT count(*)=2 FROM plan_batch WHERE (doc->>'n')::numeric>9980));
RESET ROLE;
SELECT splitjson.check_table('plan_batch',true);
SELECT '0.4.0 actual compound B-tree, ordered query, invalidation and RLS planning passed';
