-- Structured compound B-trees; no executable expression text in the API.
CREATE FUNCTION splitjson._compound_definition(m splitjson._tables,p_spec jsonb,p_require_guards boolean)
RETURNS TABLE(keys_sql text,include_sql text,expressions text[],options integer[],includes text[],is_unique boolean)
LANGUAGE plpgsql STABLE SET search_path=pg_catalog,pg_temp
AS $$
DECLARE k jsonb; slot integer; expr text; col text; physical text; direction text; nulls_order text;
    key_kind text; n integer; has_id boolean:=false; coll regcollation; coll_sql text; seen text[]:='{}';
BEGIN
    IF p_spec IS NULL OR jsonb_typeof(p_spec)<>'object' OR jsonb_typeof(p_spec->'keys') IS DISTINCT FROM 'array' OR
       jsonb_array_length(p_spec->'keys') NOT BETWEEN 1 AND 8 OR
       EXISTS(SELECT 1 FROM jsonb_object_keys(p_spec) x WHERE x NOT IN ('keys','include','unique')) OR
       (p_spec ? 'unique' AND jsonb_typeof(p_spec->'unique')<>'boolean') OR
       (p_spec ? 'include' AND jsonb_typeof(p_spec->'include')<>'array') THEN
        RAISE EXCEPTION 'invalid compound index specification' USING ERRCODE='22023'; END IF;
    expressions:='{}'; options:='{}'; includes:='{}'; keys_sql:=''; include_sql:=''; is_unique:=coalesce((p_spec->>'unique')::boolean,false);
    FOR k IN SELECT value FROM jsonb_array_elements(p_spec->'keys') LOOP
        IF jsonb_typeof(k)<>'object' OR (k ? 'column')=(k ? 'path') OR
           EXISTS(SELECT 1 FROM jsonb_object_keys(k) x WHERE x NOT IN ('column','path','kind','collation','order','nulls')) OR
           (k ? 'collation' AND (jsonb_typeof(k->'collation')<>'string' OR octet_length(k->>'collation')>63)) OR
           (k ? 'order' AND jsonb_typeof(k->'order')<>'string') OR (k ? 'nulls' AND jsonb_typeof(k->'nulls')<>'string') THEN
            RAISE EXCEPTION 'invalid structured key' USING ERRCODE='22023'; END IF;
        direction:=coalesce(upper(k->>'order'),'ASC'); nulls_order:=coalesce(upper(k->>'nulls'),CASE WHEN direction='ASC' THEN 'LAST' ELSE 'FIRST' END);
        IF direction NOT IN ('ASC','DESC') OR nulls_order NOT IN ('FIRST','LAST') THEN
            RAISE EXCEPTION 'invalid key order or NULLS order' USING ERRCODE='22023'; END IF;
        IF k ? 'path' THEN
            SELECT ord::integer INTO slot FROM jsonb_array_elements(m.paths) WITH ORDINALITY p(path,ord) WHERE path=k->'path';
            IF slot IS NULL THEN RAISE EXCEPTION 'key path must be an exact hot slot' USING ERRCODE='22023'; END IF;
            key_kind:=coalesce(k->>'kind','jsonb'); expr:=splitjson._index_expression(slot,key_kind,(k->>'collation')::name);
            IF p_require_guards AND key_kind IN ('numeric','boolean') AND NOT EXISTS(SELECT 1 FROM splitjson._slot_types t WHERE t.view_name=m.view_name AND t.path=k->'path' AND t.kind=key_kind) THEN
                RAISE EXCEPTION 'declare typed path before concurrent DDL/registration' USING ERRCODE='55000'; END IF;
        ELSE
            col:=k->>'column';
            IF jsonb_typeof(k->'column')<>'string' OR k ? 'kind' OR (col<>'id' AND NOT m.business_columns ? col) THEN
                RAISE EXCEPTION 'column key requires id or a business column' USING ERRCODE='22023'; END IF;
            has_id:=has_id OR col='id'; physical:='id';
            IF col<>'id' THEN SELECT 'extra_'||i INTO physical FROM (SELECT key,row_number() OVER(ORDER BY key COLLATE "C") i FROM jsonb_each(m.business_columns)) e WHERE key=col; END IF;
            expr:=quote_ident(physical);
            IF k ? 'collation' THEN
                coll:=splitjson._collation((k->>'collation')::name);
                IF NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid=m.storage_name::regclass AND attname=physical AND attcollation<>0) THEN
                    RAISE EXCEPTION 'collation requires a collatable column' USING ERRCODE='22023'; END IF;
                SELECT format('%I.%I',n.nspname,c.collname) INTO coll_sql FROM pg_collation c JOIN pg_namespace n ON n.oid=c.collnamespace WHERE c.oid=coll;
                expr:=format('(%s COLLATE %s)',expr,coll_sql);
            END IF;
        END IF;
        IF expr=ANY(seen) THEN RAISE EXCEPTION 'duplicate index key' USING ERRCODE='22023'; END IF;
        seen:=array_append(seen,expr); expressions:=array_append(expressions,expr);
        options:=array_append(options,(CASE WHEN direction='DESC' THEN 1 ELSE 0 END)+(CASE WHEN nulls_order='FIRST' THEN 2 ELSE 0 END));
        keys_sql:=keys_sql||CASE WHEN keys_sql='' THEN '' ELSE ',' END||expr||' '||direction||' NULLS '||nulls_order;
    END LOOP;
    FOR k IN SELECT value FROM jsonb_array_elements(coalesce(p_spec->'include','[]')) LOOP
        col:=k #>> '{}'; physical:='id';
        IF jsonb_typeof(k)<>'string' OR (col<>'id' AND NOT m.business_columns ? col) THEN
            RAISE EXCEPTION 'INCLUDE requires id or business columns' USING ERRCODE='22023'; END IF;
        IF col<>'id' THEN SELECT 'extra_'||i INTO physical FROM (SELECT key,row_number() OVER(ORDER BY key COLLATE "C") i FROM jsonb_each(m.business_columns)) e WHERE key=col; END IF;
        IF physical=ANY(includes) OR EXISTS(SELECT 1 FROM jsonb_array_elements(p_spec->'keys') e WHERE e->>'column'=col) THEN
            RAISE EXCEPTION 'duplicate INCLUDE/key column' USING ERRCODE='22023'; END IF;
        includes:=array_append(includes,physical);
    END LOOP;
    IF cardinality(includes)+cardinality(expressions)>32 OR (is_unique AND m.storage_mode<>'heap' AND NOT has_id) THEN
        RAISE EXCEPTION 'too many index attributes or partitioned unique index lacks id key' USING ERRCODE='22023'; END IF;
    IF cardinality(includes)>0 THEN SELECT ' INCLUDE ('||string_agg(quote_ident(x),',')||')' INTO include_sql FROM unnest(includes) x; END IF;
    RETURN NEXT;
END $$;

CREATE FUNCTION splitjson.register_compound_index(p_table regclass,p_index regclass,p_spec jsonb) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp
AS $$
DECLARE m splitjson._tables%ROWTYPE; d record;
BEGIN
    m:=splitjson._lookup(p_table,'SELECT'); PERFORM splitjson._assert_idle(p_table);
    SELECT * INTO d FROM splitjson._compound_definition(m,p_spec,true);
    IF p_index IS NULL OR NOT splitjson._compound_index_match(p_index,m.storage_name::regclass,d.expressions,d.includes,d.options,d.is_unique) OR
       EXISTS(SELECT 1 FROM pg_index i CROSS JOIN LATERAL unnest(i.indclass) c JOIN pg_opclass o ON o.oid=c WHERE i.indexrelid=p_index AND NOT o.opcdefault) THEN
        RAISE EXCEPTION 'compound index definition, validity or default opclass does not match' USING ERRCODE='55000'; END IF;
    INSERT INTO splitjson._compound_indexes(view_name,index_name,spec,definition)
        VALUES(m.view_name,splitjson._qualified_name(p_index),p_spec,pg_get_indexdef(p_index))
        ON CONFLICT(index_name) DO UPDATE SET spec=EXCLUDED.spec,definition=EXCLUDED.definition;
END $$;

CREATE FUNCTION splitjson.create_compound_index(p_table regclass,p_name text,p_spec jsonb) RETURNS regclass
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp
AS $$
DECLARE m splitjson._tables%ROWTYPE; names text[]; d record; k jsonb; idx regclass;
BEGIN
    m:=splitjson._lookup(p_table,'SELECT'); PERFORM splitjson._assert_idle(p_table); names:=parse_ident(p_name,true);
    IF p_name IS NULL OR cardinality(names)<>1 OR octet_length(names[1])>63 THEN RAISE EXCEPTION 'simple index name required' USING ERRCODE='22023'; END IF;
    SELECT * INTO d FROM splitjson._compound_definition(m,p_spec,false);
    FOR k IN SELECT value FROM jsonb_array_elements(p_spec->'keys') WHERE value->>'kind' IN ('numeric','boolean') LOOP
        PERFORM splitjson._api_declare_path_type(p_table,k->'path',k->>'kind'); END LOOP;
    EXECUTE format('CREATE %sINDEX %I ON %s USING btree (%s)%s',CASE WHEN d.is_unique THEN 'UNIQUE ' ELSE '' END,names[1],m.storage_name,d.keys_sql,d.include_sql);
    idx:=format('splitjson_storage.%I',names[1])::regclass;
    PERFORM splitjson._api_register_compound_index(p_table,idx,p_spec); RETURN idx;
END $$;

CREATE FUNCTION splitjson.compound_index_ddl(p_table regclass,p_name text,p_spec jsonb) RETURNS SETOF text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp
AS $$
DECLARE m splitjson._tables%ROWTYPE; names text[]; d record; leaf text; idx text; parent text;
BEGIN
    m:=splitjson._lookup(p_table,'SELECT'); PERFORM splitjson._assert_idle(p_table); names:=parse_ident(p_name,true);
    IF p_name IS NULL OR cardinality(names)<>1 OR octet_length(names[1])>63 THEN RAISE EXCEPTION 'simple index name required' USING ERRCODE='22023'; END IF;
    SELECT * INTO d FROM splitjson._compound_definition(m,p_spec,true); parent:=format('splitjson_storage.%I',names[1]);
    IF m.storage_mode='heap' THEN
        RETURN NEXT format('CREATE %sINDEX CONCURRENTLY %I ON %s USING btree (%s)%s;',CASE WHEN d.is_unique THEN 'UNIQUE ' ELSE '' END,names[1],m.storage_name,d.keys_sql,d.include_sql);
    ELSE
        RETURN NEXT format('CREATE %sINDEX %I ON ONLY %s USING btree (%s)%s;',CASE WHEN d.is_unique THEN 'UNIQUE ' ELSE '' END,names[1],m.storage_name,d.keys_sql,d.include_sql);
        FOR leaf IN SELECT relation_name FROM splitjson._leaves WHERE view_name=m.view_name ORDER BY relation_name LOOP
            idx:=format('splitjson_storage.%I',left(names[1],38)||'_'||substr(md5(leaf),1,16));
            RETURN NEXT format('CREATE %sINDEX CONCURRENTLY %I ON %s USING btree (%s)%s;',CASE WHEN d.is_unique THEN 'UNIQUE ' ELSE '' END,(parse_ident(idx,true))[2],leaf,d.keys_sql,d.include_sql);
            RETURN NEXT format('ALTER INDEX %s ATTACH PARTITION %s;',parent,idx);
        END LOOP;
    END IF;
    RETURN NEXT format('SELECT splitjson.register_compound_index(%L::regclass,%L::regclass,%L::jsonb);',m.view_name,parent,p_spec);
END $$;

CREATE FUNCTION splitjson.drop_compound_index(p_table regclass,p_index regclass) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp
AS $$
DECLARE m splitjson._tables%ROWTYPE; idx text;
BEGIN
    m:=splitjson._lookup(p_table,'SELECT'); PERFORM splitjson._assert_idle(p_table);
    SELECT index_name INTO idx FROM splitjson._compound_indexes WHERE view_name=m.view_name AND index_name=splitjson._qualified_name(p_index);
    IF idx IS NULL THEN RAISE EXCEPTION 'registered compound index required' USING ERRCODE='22023'; END IF;
    DELETE FROM splitjson._compound_indexes WHERE index_name=idx; EXECUTE format('DROP INDEX %s',idx);
END $$;

CREATE OR REPLACE FUNCTION splitjson._validate_mapping(p_meta splitjson._tables) RETURNS void
LANGUAGE plpgsql STABLE SET search_path=pg_catalog,pg_temp
AS $$
DECLARE v oid; s oid; installer oid; hot_count integer; expected_count integer; leaf record;
BEGIN
    v:=to_regclass(p_meta.view_name); s:=to_regclass(p_meta.storage_name);
    SELECT extowner INTO installer FROM pg_extension WHERE extname='pg_splitjson';
    IF EXISTS(SELECT 1 FROM pg_namespace n CROSS JOIN LATERAL aclexplode(coalesce(n.nspacl,acldefault('n',n.nspowner))) a
        WHERE n.nspname='splitjson_storage' AND a.grantee<>installer) OR
       EXISTS(SELECT 1 FROM pg_namespace WHERE nspname IN ('splitjson','splitjson_storage') AND nspowner<>installer) OR
       EXISTS(SELECT 1 FROM pg_namespace n CROSS JOIN LATERAL aclexplode(coalesce(n.nspacl,acldefault('n',n.nspowner))) a
        WHERE n.nspname='splitjson' AND a.grantee<>installer AND a.privilege_type='CREATE') THEN
        RAISE EXCEPTION 'private schema ownership or ACL has drifted' USING ERRCODE='55000'; END IF;
    IF v IS NULL OR s IS NULL OR
       NOT EXISTS(SELECT 1 FROM pg_class WHERE oid=v AND relkind='v' AND relowner=installer
          AND reloptions @> ARRAY['security_barrier=true'] AND
          coalesce(reloptions @> ARRAY['security_invoker=true'],false)=p_meta.rls_enabled) OR
       NOT EXISTS(SELECT 1 FROM pg_class WHERE oid=s AND relkind=CASE WHEN p_meta.storage_mode='heap' THEN 'r'::"char" ELSE 'p'::"char" END
          AND relowner=installer AND relpersistence='p' AND relnamespace=to_regnamespace('splitjson_storage')
          AND relrowsecurity=p_meta.rls_enabled AND relforcerowsecurity=p_meta.rls_force) THEN
        RAISE EXCEPTION 'invalid managed relation, ownership, RLS or storage layout: %',p_meta.view_name USING ERRCODE='55000';
    END IF;
    IF EXISTS(SELECT 1 FROM splitjson._jobs j WHERE j.source_name=p_meta.view_name AND j.state NOT IN ('completed','aborted') AND
        (j.source_epoch<>p_meta.layout_epoch OR j.source_fingerprint<>splitjson._capture_fingerprint(p_meta))) THEN
        RAISE EXCEPTION 'active migration source definition has drifted' USING ERRCODE='55000'; END IF;
    IF EXISTS(SELECT 1 FROM splitjson._replicas r WHERE r.view_name=p_meta.view_name AND r.state NOT IN ('detached','promoted') AND
       (r.fingerprint<>splitjson._replication_fingerprint(p_meta) OR (r.detail ? 'source_fingerprint' AND r.detail->>'source_fingerprint'<>splitjson._capture_fingerprint(p_meta)))) THEN
        RAISE EXCEPTION 'active replication layout/security definition has drifted' USING ERRCODE='55000'; END IF;
    PERFORM splitjson.validate_paths(p_meta.paths);
    hot_count:=jsonb_array_length(p_meta.paths);
    expected_count:=3+hot_count+(SELECT count(*) FROM jsonb_object_keys(p_meta.business_columns));
    IF hot_count=0 OR jsonb_array_length(p_meta.storage_definition) IS DISTINCT FROM expected_count OR
       (p_meta.storage_mode<>'heap' AND NOT EXISTS(SELECT 1 FROM pg_partitioned_table WHERE partrelid=s AND partnatts=1 AND partattrs[0]=1 AND
            partstrat=CASE WHEN p_meta.storage_mode='hash' THEN 'h'::"char" ELSE 'r'::"char" END)) OR
       splitjson._storage_definition(s) IS DISTINCT FROM p_meta.storage_definition OR
       splitjson._view_definition(v) IS DISTINCT FROM p_meta.view_definition OR
       NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid=s AND attnum=1 AND attname='id' AND atttypid='int8'::regtype AND attnotnull) OR
       NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid=s AND attnum=2 AND attname='cold' AND atttypid='splitjson.cold'::regtype AND attnotnull AND attstorage='e') OR
       NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid=s AND attname='row_revision' AND atttypid='int8'::regtype AND attnotnull) OR
       NOT EXISTS(SELECT 1 FROM pg_index WHERE indrelid=s AND indisprimary AND indisvalid AND indnkeyatts=1 AND indkey[0]=1) OR
       NOT EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid=v AND tgname='pg_splitjson_write' AND tgfoid='splitjson._view_write()'::regprocedure AND tgenabled='O' AND tgtype=93) OR
       NOT EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid=s AND tgname=format('pg_splitjson_revision_%s',md5(p_meta.storage_name))
          AND tgfoid='splitjson._revision_write()'::regprocedure AND tgenabled='O' AND tgtype=23) OR
       NOT EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid=s AND tgname='pg_splitjson_fence'
          AND tgfoid='splitjson._storage_write_guard()'::regprocedure AND tgenabled='O' AND tgtype=62) OR
       EXISTS(SELECT 1 FROM generate_series(1,hot_count) i WHERE NOT EXISTS(SELECT 1 FROM pg_attribute WHERE attrelid=s AND attname='hot_'||i AND atttypid='jsonb'::regtype AND NOT attisdropped)) OR
       EXISTS(SELECT 1 FROM pg_class c CROSS JOIN LATERAL aclexplode(c.relacl) a WHERE c.oid=s AND a.grantee<>installer) OR
       EXISTS(SELECT 1 FROM pg_attribute t CROSS JOIN LATERAL aclexplode(t.attacl) a WHERE t.attrelid=s AND a.grantee<>installer) OR
       splitjson._policy_definition(s) IS DISTINCT FROM p_meta.policy_definition OR
       (p_meta.revision_initialized AND NOT EXISTS(SELECT 1 FROM pg_class c JOIN pg_sequence q ON q.seqrelid=c.oid WHERE c.oid=to_regclass(p_meta.revision_sequence)
          AND c.relowner=installer AND c.relnamespace='splitjson'::regnamespace AND NOT q.seqcycle AND q.seqincrement=1 AND q.seqmin=1 AND q.seqtypid='int8'::regtype)) OR
       EXISTS(SELECT 1 FROM pg_class c CROSS JOIN LATERAL aclexplode(c.relacl) a WHERE c.oid=to_regclass(p_meta.revision_sequence) AND a.grantee<>installer) THEN
        RAISE EXCEPTION 'managed mapping has drifted: %; restore its layout before use',p_meta.view_name USING ERRCODE='55000';
    END IF;
    IF EXISTS(SELECT 1 FROM splitjson._slot_types t WHERE t.view_name=p_meta.view_name AND NOT EXISTS(SELECT 1 FROM pg_constraint c WHERE c.conrelid=s AND c.conname=t.guard_name AND c.convalidated AND pg_get_constraintdef(c.oid,true)=t.definition)) THEN
        RAISE EXCEPTION 'managed path type guard has drifted' USING ERRCODE='55000'; END IF;
    -- Dropping an index is allowed. Remove stale registrations in the DDL guard;
    -- live registrations must retain their canonical definition.
    IF EXISTS(SELECT 1 FROM splitjson._path_indexes i WHERE i.view_name=p_meta.view_name AND to_regclass(i.index_name) IS NOT NULL AND pg_get_indexdef(to_regclass(i.index_name)) IS DISTINCT FROM i.definition) THEN
        RAISE EXCEPTION 'managed path index has drifted' USING ERRCODE='55000'; END IF;
    IF EXISTS(SELECT 1 FROM splitjson._compound_indexes i WHERE i.view_name=p_meta.view_name AND
        (to_regclass(i.index_name) IS NULL OR pg_get_indexdef(to_regclass(i.index_name)) IS DISTINCT FROM i.definition OR
         NOT EXISTS(SELECT 1 FROM pg_index WHERE indexrelid=to_regclass(i.index_name) AND indisvalid AND indisready))) THEN
        RAISE EXCEPTION 'managed compound index has drifted' USING ERRCODE='55000'; END IF;
    FOR leaf IN SELECT l.*,c.oid,c.relowner,c.relkind,c.relrowsecurity,c.relforcerowsecurity,c.relacl,c.relnamespace FROM splitjson._leaves l
        LEFT JOIN pg_class c ON c.oid=to_regclass(l.relation_name) WHERE l.view_name=p_meta.view_name LOOP
        IF leaf.oid IS NULL OR leaf.relowner<>installer OR leaf.relkind<>'r' OR leaf.relrowsecurity OR leaf.relforcerowsecurity OR
           leaf.relnamespace<>to_regnamespace('splitjson_storage') OR
           NOT EXISTS(SELECT 1 FROM pg_inherits WHERE inhparent=s AND inhrelid=leaf.oid) OR
           splitjson._storage_definition(leaf.oid) IS DISTINCT FROM p_meta.storage_definition OR
           (SELECT pg_get_expr(relpartbound,oid) FROM pg_class WHERE oid=leaf.oid) IS DISTINCT FROM leaf.bound OR
           splitjson._partition_bound(leaf.oid) IS DISTINCT FROM leaf.bound_spec OR
           EXISTS(SELECT 1 FROM aclexplode(leaf.relacl) a WHERE a.grantee<>installer) OR
           EXISTS(SELECT 1 FROM pg_attribute t CROSS JOIN LATERAL aclexplode(t.attacl) a WHERE t.attrelid=leaf.oid AND a.grantee<>installer) OR
           NOT EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid=leaf.oid AND tgname=format('pg_splitjson_revision_%s',md5(p_meta.storage_name)) AND
                tgfoid='splitjson._revision_write()'::regprocedure AND tgenabled='O' AND tgtype=23) OR
           NOT EXISTS(SELECT 1 FROM pg_index WHERE indrelid=leaf.oid AND indisprimary AND indisvalid AND indnkeyatts=1 AND indkey[0]=1) OR
           EXISTS(SELECT 1 FROM pg_inherits WHERE inhparent=leaf.oid) OR
           EXISTS(SELECT 1 FROM pg_policy WHERE polrelid=leaf.oid) THEN
            RAISE EXCEPTION 'managed partition has drifted: %',leaf.relation_name USING ERRCODE='55000';
        END IF;
    END LOOP;
    IF (SELECT count(*) FROM pg_inherits WHERE inhparent=s)<>(SELECT count(*) FROM splitjson._leaves WHERE view_name=p_meta.view_name) THEN
        RAISE EXCEPTION 'unregistered partition attached to %',p_meta.view_name USING ERRCODE='55000'; END IF;
END $$;
