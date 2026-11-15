-- 0.4.0 declarative manifests remain format 2; 0.3.0 inputs are accepted.
CREATE FUNCTION splitjson._schema_plan_030(p_meta splitjson._tables,p_copy jsonb) RETURNS jsonb
LANGUAGE plpgsql STABLE SET search_path=pg_catalog,pg_temp
AS $$
DECLARE plan jsonb:='[]'; item record; selected text; n integer; def_value jsonb; path jsonb;
BEGIN
    IF p_copy IS NULL OR jsonb_typeof(p_copy)<>'array' OR EXISTS(SELECT 1 FROM jsonb_array_elements(p_copy) x WHERE jsonb_typeof(x)<>'string' OR x #>> '{}' NOT IN ('not_null','defaults','checks','indexes','rls','acl','collation')) THEN
        RAISE EXCEPTION 'invalid schema copy selection' USING ERRCODE='22023'; END IF;
    FOR selected IN SELECT jsonb_array_elements_text(p_copy) LOOP
        IF selected='not_null' THEN
            FOR item IN SELECT attname,attnum FROM pg_attribute WHERE attrelid=p_meta.storage_name::regclass AND attname LIKE 'extra_%' AND attnotnull LOOP
                n:=substr(item.attname,7)::integer;
                SELECT key INTO selected FROM (SELECT key,row_number() OVER(ORDER BY key COLLATE "C") i FROM jsonb_each(p_meta.business_columns)) x WHERE i=n;
                plan:=plan||jsonb_build_array(jsonb_build_object('category','not_null','status','apply','column',selected));
            END LOOP;
        ELSIF selected='defaults' THEN
            FOR item IN SELECT d.oid,a.attname,pg_get_expr(d.adbin,d.adrelid) expression,d.adbin::text node FROM pg_attrdef d JOIN pg_attribute a ON a.attrelid=d.adrelid AND a.attnum=d.adnum WHERE d.adrelid=p_meta.storage_name::regclass AND a.attname LIKE 'extra_%' LOOP
                n:=substr(item.attname,7)::integer;
                SELECT key INTO selected FROM (SELECT key,row_number() OVER(ORDER BY key COLLATE "C") i FROM jsonb_each(p_meta.business_columns)) x WHERE i=n;
                -- Inspect native expression nodes; permit only builtin immutable
                -- constant expressions. User functions/domains are manual.
                IF splitjson._constant_default(item.oid) THEN
                    SELECT q.value INTO def_value FROM splitjson._query(format('SELECT to_jsonb(%s)',item.expression),ARRAY[]::regtype[],ARRAY[]::text[],true) q(value jsonb);
                    plan:=plan||jsonb_build_array(jsonb_build_object('category','defaults','status','apply','column',selected,'value',def_value));
                ELSE plan:=plan||jsonb_build_array(jsonb_build_object('category','defaults','status','manual','column',selected,'reason','nonconstant default; sequences and functions are not copied')); END IF;
            END LOOP;
        ELSIF selected='checks' THEN
            FOR item IN SELECT f.constraint_name,f.path,f.json_type,f.required FROM splitjson._field_checks f WHERE f.view_name=p_meta.view_name LOOP
                plan:=plan||jsonb_build_array(jsonb_build_object('category','checks','status','apply','name',item.constraint_name,'path',item.path,'type',item.json_type,'required',item.required));
            END LOOP;
            FOR item IN SELECT c.conname,c.contype FROM pg_constraint c WHERE c.conrelid=p_meta.storage_name::regclass AND contype IN ('c','f','u','x') AND
                c.conname NOT IN (SELECT f.constraint_name FROM splitjson._field_checks f WHERE f.view_name=p_meta.view_name UNION ALL SELECT t.guard_name FROM splitjson._slot_types t WHERE t.view_name=p_meta.view_name) LOOP
                plan:=plan||jsonb_build_array(jsonb_build_object('category','checks','status','manual','name',item.conname,'reason','unregistered CHECK, foreign key, unique or exclusion dependency')); END LOOP;
        ELSIF selected='indexes' THEN
            FOR item IN SELECT * FROM splitjson._path_indexes WHERE view_name=p_meta.view_name AND to_regclass(index_name) IS NOT NULL LOOP
                plan:=plan||jsonb_build_array(jsonb_build_object('category','indexes','status','apply','path',item.path,'kind',item.kind,'collation',item.collation_name)); END LOOP;
            FOR item IN SELECT indexrelid::regclass::text name FROM pg_index WHERE indrelid=p_meta.storage_name::regclass AND NOT indisprimary AND indexrelid NOT IN (SELECT to_regclass(index_name) FROM splitjson._path_indexes WHERE view_name=p_meta.view_name) LOOP
                plan:=plan||jsonb_build_array(jsonb_build_object('category','indexes','status','manual','name',item.name,'reason','unregistered index expression')); END LOOP;
        ELSIF selected='rls' THEN
            plan:=plan||jsonb_build_array(jsonb_build_object('category','rls','status','apply','enabled',p_meta.rls_enabled,'force',p_meta.rls_force,
                'policies',coalesce((SELECT jsonb_agg(to_jsonb(p)-'view_name') FROM splitjson._policies p WHERE view_name=p_meta.view_name),'[]')));
        ELSIF selected='acl' THEN
            FOR item IN SELECT a.grantee,bool_or(a.privilege_type IN ('INSERT','UPDATE','DELETE')) writable,
                array_agg(DISTINCT a.privilege_type ORDER BY a.privilege_type) privileges,bool_or(a.is_grantable) grantable
                FROM pg_class c CROSS JOIN LATERAL aclexplode(c.relacl) a
                WHERE c.oid=p_meta.view_name::regclass AND a.grantee<>c.relowner GROUP BY a.grantee LOOP
                IF item.grantee=0 OR item.grantable OR item.privileges NOT IN (ARRAY['SELECT'],ARRAY['DELETE','INSERT','SELECT','UPDATE']) THEN
                    plan:=plan||jsonb_build_array(jsonb_build_object('category','acl','status','manual','reason','PUBLIC, partial/special privileges or grant options require an exact manual ACL deployment'));
                ELSE
                    plan:=plan||jsonb_build_array(jsonb_build_object('category','acl','status','apply','role',pg_get_userbyid(item.grantee),'mode',CASE WHEN item.writable THEN 'write' ELSE 'read' END));
                END IF;
            END LOOP;
            IF EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid=p_meta.view_name::regclass AND attacl IS NOT NULL) THEN
                plan:=plan||jsonb_build_array(jsonb_build_object('category','acl','status','manual','reason','column ACL requires explicit review')); END IF;
        ELSIF selected='collation' THEN
            FOR item IN SELECT a.attname,a.attcollation::regcollation::text coll FROM pg_attribute a JOIN pg_type t ON t.oid=a.atttypid
                WHERE a.attrelid=p_meta.storage_name::regclass AND a.attname LIKE 'extra_%' AND a.attcollation<>t.typcollation LOOP
                n:=substr(item.attname,7)::integer;
                SELECT key INTO selected FROM (SELECT key,row_number() OVER(ORDER BY key COLLATE "C") i FROM jsonb_each(p_meta.business_columns)) x WHERE i=n;
                plan:=plan||jsonb_build_array(jsonb_build_object('category','collation','status','apply','column',selected,'collation',item.coll)); END LOOP;
        END IF;
    END LOOP;
    IF EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid=p_meta.storage_name::regclass AND NOT tgisinternal AND tgfoid NOT IN ('splitjson._revision_write()'::regprocedure,'splitjson._storage_write_guard()'::regprocedure)) THEN
        plan:=plan||jsonb_build_array(jsonb_build_object('category','triggers','status','manual','reason','user triggers are never copied')); END IF;
    RETURN plan;
END $$;

CREATE OR REPLACE FUNCTION splitjson._schema_plan(p_meta splitjson._tables,p_copy jsonb) RETURNS jsonb
LANGUAGE plpgsql STABLE SET search_path=pg_catalog,pg_temp
AS $$
DECLARE result jsonb; selected jsonb; item record;
BEGIN
    IF p_copy IS NULL OR jsonb_typeof(p_copy)<>'array' THEN RAISE EXCEPTION 'invalid schema selection' USING ERRCODE='22023'; END IF;
    SELECT coalesce(jsonb_agg(e),'[]') INTO selected FROM jsonb_array_elements(p_copy) e WHERE e<>'"compound_indexes"'::jsonb;
    result:=splitjson._schema_plan_030(p_meta,selected);
    IF p_copy ? 'compound_indexes' THEN
        SELECT coalesce(jsonb_agg(e),'[]') INTO result FROM jsonb_array_elements(result) e
            WHERE NOT (e->>'category'='indexes' AND e->>'status'='manual' AND EXISTS(SELECT 1 FROM splitjson._compound_indexes i WHERE i.view_name=p_meta.view_name AND i.index_name=e->>'name'));
        FOR item IN SELECT * FROM splitjson._compound_indexes WHERE view_name=p_meta.view_name AND to_regclass(index_name) IS NOT NULL ORDER BY index_name LOOP
            result:=result||jsonb_build_array(jsonb_build_object('category','compound_indexes','status','apply','spec',item.spec));
        END LOOP;
    END IF;
    RETURN result;
END $$;
CREATE OR REPLACE FUNCTION splitjson.export_manifest(p_table regclass,p_subset boolean,p_copy jsonb DEFAULT '[]') RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,pg_temp
AS $$
DECLARE m splitjson._tables%ROWTYPE;
BEGIN
    m:=splitjson._lookup(p_table,'SELECT'); PERFORM splitjson._export_access(m,p_subset);
    PERFORM q.id FROM splitjson._query(format('SELECT id FROM %s LIMIT 0',m.storage_name),ARRAY[]::regtype[],ARRAY[]::text[],true) q(id bigint);
    RETURN jsonb_build_object('format',2,'extension','pg_splitjson','version','0.4.0','view',m.view_name,'storage',m.storage_name,
        'epoch',m.layout_epoch,'generation',m.layout_generation,'mode',m.storage_mode,'partition_spec',m.partition_spec,
        'paths',m.paths,'business_columns',m.business_columns,'storage_definition',m.storage_definition,'subset',p_subset,
        'schema_plan',splitjson._schema_plan(m,p_copy),'credentials',NULL);
END $$;
CREATE OR REPLACE FUNCTION splitjson.import_manifest(p_manifest jsonb,p_target text,p_options jsonb DEFAULT '{}') RETURNS regclass
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp
AS $$
DECLARE target regclass; item jsonb; policy jsonb; mapped name[]; source_role text; n integer:=0; kind text; idx text;
BEGIN
    IF p_manifest IS NULL OR p_manifest->>'format' IS DISTINCT FROM '2' OR p_manifest->>'extension' IS DISTINCT FROM 'pg_splitjson' OR coalesce(p_manifest->>'version','') NOT IN ('0.3.0','0.4.0') OR
       jsonb_typeof(p_manifest->'business_columns')<>'object' OR jsonb_typeof(p_manifest->'paths')<>'array' OR
       jsonb_typeof(p_manifest->'schema_plan')<>'array' OR p_manifest->>'mode' NOT IN ('heap','hash','range') OR p_target IS NULL OR
       p_options IS NULL OR jsonb_typeof(p_options)<>'object' OR
       EXISTS(SELECT 1 FROM jsonb_object_keys(p_options) k WHERE k NOT IN ('ignore_manual','role_map','paths','partition_spec')) THEN
        RAISE EXCEPTION 'invalid import manifest/options' USING ERRCODE='22023'; END IF;
    IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_manifest->'schema_plan') e WHERE e->>'status'<>'apply') AND
       NOT coalesce((p_options->>'ignore_manual')::boolean,false) THEN
        RAISE EXCEPTION 'schema plan contains manual/rejected dependencies; review explicitly' USING ERRCODE='0A000'; END IF;
    IF p_manifest->>'mode'='heap' AND NOT p_options ? 'partition_spec' THEN
        target:=splitjson._api_create_table(p_target,coalesce(p_options->'paths',p_manifest->'paths'),p_manifest->'business_columns');
    ELSE target:=splitjson._api_create_partitioned_table(p_target,coalesce(p_options->'paths',p_manifest->'paths'),p_manifest->'business_columns',coalesce(p_options->'partition_spec',p_manifest->'partition_spec')); END IF;
    FOR item IN SELECT value FROM jsonb_array_elements(p_manifest->'schema_plan') LOOP
        IF item->>'status'<>'apply' THEN CONTINUE; END IF;
        kind:=item->>'category';
        IF kind='not_null' THEN PERFORM splitjson._api_set_business_not_null(target,item->>'column',true);
        ELSIF kind='defaults' THEN PERFORM splitjson._api_set_business_default(target,item->>'column',item->'value');
        ELSIF kind='checks' THEN PERFORM splitjson._api_add_field_check(target,item->>'name',item->'path',item->>'type',(item->>'required')::boolean);
        ELSIF kind='indexes' THEN n:=n+1; idx:='sj_import_'||target::oid||'_'||n;
            PERFORM splitjson._api_create_path_index(target,idx,item->'path',item->>'kind',(item->>'collation')::name);
        ELSIF kind='compound_indexes' THEN n:=n+1; idx:='sj_import_'||target::oid||'_c_'||n;
            PERFORM splitjson._api_create_compound_index(target,idx,item->'spec');
        ELSIF kind='collation' THEN target:=splitjson._api_set_business_collation(target,item->>'column',(item->>'collation')::name);
        ELSIF kind='rls' THEN
            FOR policy IN SELECT value FROM jsonb_array_elements(item->'policies') LOOP
                mapped:='{}';
                FOR source_role IN SELECT jsonb_array_elements_text(policy->'roles') LOOP
                    IF lower(source_role)='public' THEN mapped:=array_append(mapped,'public');
                    ELSIF p_options->'role_map' ? source_role THEN mapped:=array_append(mapped,(p_options->'role_map'->>source_role)::name);
                    ELSE RAISE EXCEPTION 'explicit existing role mapping required' USING ERRCODE='42704'; END IF;
                END LOOP;
                PERFORM splitjson._api_set_policy(target,policy->>'policy_name',policy->>'command',mapped,policy->>'using_expression',policy->>'check_expression',(policy->>'restrictive')::boolean);
            END LOOP;
            PERFORM splitjson._api_enable_rls(target,(item->>'enabled')::boolean,(item->>'force')::boolean);
        ELSIF kind='acl' THEN
            source_role:=item->>'role';
            IF NOT p_options->'role_map' ? source_role THEN RAISE EXCEPTION 'explicit ACL role mapping required' USING ERRCODE='42704'; END IF;
            PERFORM splitjson._api_grant_access(target,(p_options->'role_map'->>source_role)::regrole,item->>'mode');
        ELSE RAISE EXCEPTION 'unsupported declarative schema item' USING ERRCODE='0A000'; END IF;
    END LOOP;
    RETURN target;
END $$;

CREATE FUNCTION splitjson.import_rows(p_table regclass,p_rows jsonb) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp
AS $$
DECLARE m splitjson._tables%ROWTYPE; row_data jsonb; key text; n integer:=0; columns text:='id,cold'; projection text; count_rows bigint;
BEGIN
    m:=splitjson._lookup(p_table,'INSERT');
    IF p_rows IS NULL OR jsonb_typeof(p_rows)<>'array' OR jsonb_array_length(p_rows)>128 OR octet_length(p_rows::text)>8388608 THEN
        RAISE EXCEPTION 'import batch requires 0 to 128 rows and at most 8 MiB' USING ERRCODE='22023'; END IF;
    FOR row_data IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
        IF jsonb_typeof(row_data)<>'object' OR NOT row_data ? 'id' OR NOT row_data ? 'doc' OR
           jsonb_typeof(row_data->'business') IS DISTINCT FROM 'object' OR
           EXISTS(SELECT 1 FROM jsonb_object_keys(row_data) k WHERE k NOT IN ('id','doc','business')) OR
           EXISTS(SELECT 1 FROM jsonb_each(row_data->'business') e WHERE NOT m.business_columns ? e.key OR jsonb_typeof(e.value) NOT IN ('string','null')) THEN
            RAISE EXCEPTION 'invalid logical import row' USING ERRCODE='22023'; END IF;
    END LOOP;
    projection:=format('(r->>''id'')::bigint,splitjson.pack(r->''doc'',%L::jsonb)',m.paths);
    FOR n IN 1..jsonb_array_length(m.paths) LOOP
        columns:=columns||format(',hot_%s',n); projection:=projection||format(',(splitjson.slots(r->''doc'',%L::jsonb))[%s]',m.paths,n); END LOOP;
    n:=0;
    FOR key IN SELECT e.key FROM jsonb_each(m.business_columns) e ORDER BY e.key COLLATE "C" LOOP
        n:=n+1; columns:=columns||format(',extra_%s',n);
        projection:=projection||format(',((jsonb_populate_record(NULL::%s,r->''business'')).%I)',m.view_name,key); END LOOP;
    SELECT q.n INTO count_rows FROM splitjson._query_native(format('WITH inserted AS (INSERT INTO %s(%s) SELECT %s FROM jsonb_array_elements($3) r RETURNING id) SELECT count(*) FROM inserted',m.storage_name,columns,projection),NULL,NULL,p_rows,false) q(n bigint);
    RETURN count_rows;
END $$;
