-- PG SplitJSON 0.4.0 writes; Apache-2.0.
CREATE FUNCTION splitjson._validate_operations(p_operations jsonb) RETURNS void
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog,pg_temp
AS $$
DECLARE operation jsonb; path text[]; op text;
BEGIN
    IF p_operations IS NULL OR jsonb_typeof(p_operations)<>'array' OR
       jsonb_array_length(p_operations) NOT BETWEEN 1 AND 64 OR octet_length(p_operations::text)>8388608 THEN
        RAISE EXCEPTION 'operations must contain 1 to 64 items and fit 8 MiB' USING ERRCODE='22023'; END IF;
    FOR operation IN SELECT value FROM jsonb_array_elements(p_operations) LOOP
        IF jsonb_typeof(operation)<>'object' OR jsonb_typeof(operation->'op') IS DISTINCT FROM 'string' OR
           jsonb_typeof(operation->'path') IS DISTINCT FROM 'array' THEN
            RAISE EXCEPTION 'operation requires op and string-array path' USING ERRCODE='22023'; END IF;
        op:=operation->>'op';
        IF op NOT IN ('set','increment') OR EXISTS(SELECT 1 FROM jsonb_object_keys(operation) k WHERE
            k NOT IN ('op','path') AND NOT (op='set' AND k IN ('value','create_missing')) AND NOT (op='increment' AND k='delta')) OR
           (op='set' AND (NOT operation ? 'value' OR (operation ? 'create_missing' AND jsonb_typeof(operation->'create_missing')<>'boolean'))) OR
           (op='increment' AND operation ? 'delta' AND jsonb_typeof(operation->'delta')<>'number') OR
           EXISTS(SELECT 1 FROM jsonb_array_elements(operation->'path') e WHERE jsonb_typeof(e)<>'string') THEN
            RAISE EXCEPTION 'invalid operation profile' USING ERRCODE='22023'; END IF;
        path:=ARRAY(SELECT jsonb_array_elements_text(operation->'path'));
        PERFORM splitjson.assert_object_path('{}',path);
    END LOOP;
END $$;

CREATE FUNCTION splitjson._operations_hot(p_paths jsonb,p_hot jsonb[],p_operations jsonb)
RETURNS TABLE(hot_values jsonb[],touched integer[],route text)
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog,pg_temp
AS $$
DECLARE operation jsonb; path text[]; relative text[]; slot integer; value jsonb; delta numeric;
BEGIN
    hot_values:=p_hot; touched:='{}'; route:='hot-only';
    FOR operation IN SELECT e.value FROM jsonb_array_elements(p_operations) e LOOP
        path:=ARRAY(SELECT jsonb_array_elements_text(operation->'path'));
        slot:=splitjson._hot_route(p_paths,path,hot_values);
        IF slot IS NULL THEN route:='repack'; RETURN NEXT; RETURN; END IF;
        relative:=path[jsonb_array_length(p_paths->(slot-1))+1:cardinality(path)];
        IF operation->>'op'='set' THEN value:=operation->'value';
        ELSE
            value:=hot_values[slot] #> relative;
            IF value IS NULL OR jsonb_typeof(value)<>'number' THEN
                RAISE EXCEPTION 'increment target must be an existing JSON number' USING ERRCODE='22023'; END IF;
            delta:=coalesce((operation->>'delta')::numeric,1);
            value:=to_jsonb(value::text::numeric+delta);
        END IF;
        IF cardinality(relative)=0 THEN hot_values[slot]:=value;
        ELSE hot_values[slot]:=jsonb_set(hot_values[slot],relative,value,
            CASE WHEN operation->>'op'='set' THEN coalesce((operation->>'create_missing')::boolean,true) ELSE false END); END IF;
        touched:=array_append(touched,slot);
    END LOOP;
    RETURN NEXT;
END $$;

CREATE FUNCTION splitjson._operations_doc(p_doc jsonb,p_operations jsonb) RETURNS jsonb
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog,pg_temp
AS $$
DECLARE operation jsonb; path text[]; result jsonb:=p_doc; value jsonb;
BEGIN
    FOR operation IN SELECT e.value FROM jsonb_array_elements(p_operations) e LOOP
        path:=ARRAY(SELECT jsonb_array_elements_text(operation->'path'));
        IF operation->>'op'='set' THEN result:=jsonb_set(result,path,operation->'value',coalesce((operation->>'create_missing')::boolean,true));
        ELSE
            value:=result #> path;
            IF value IS NULL OR jsonb_typeof(value)<>'number' THEN
                RAISE EXCEPTION 'increment target must be an existing JSON number' USING ERRCODE='22023'; END IF;
            result:=jsonb_set(result,path,to_jsonb(value::text::numeric+coalesce((operation->>'delta')::numeric,1)),false);
        END IF;
    END LOOP;
    RETURN result;
END $$;

CREATE FUNCTION splitjson.update_rows(p_table regclass,p_changes jsonb)
RETURNS TABLE(request_no integer,id bigint,updated boolean,revision text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp
AS $$
DECLARE m splitjson._tables%ROWTYPE; req record; item jsonb; row_id bigint; rev bigint; hot jsonb[];
    changed jsonb[]; touched integer[]; route text; assignments text; original jsonb; document jsonb;
    results jsonb:='[]'; wrote boolean; affected bigint;
BEGIN
    m:=splitjson._lookup(p_table,'UPDATE'); PERFORM splitjson._lookup(p_table,'SELECT');
    IF p_changes IS NULL OR jsonb_typeof(p_changes)<>'array' OR jsonb_array_length(p_changes)>1000 OR octet_length(p_changes::text)>16777216 THEN
        RAISE EXCEPTION 'request must contain 0 to 1000 rows and fit 16 MiB' USING ERRCODE='22023'; END IF;
    FOR item IN SELECT value FROM jsonb_array_elements(p_changes) LOOP
        IF jsonb_typeof(item)<>'object' OR jsonb_typeof(item->'id') IS DISTINCT FROM 'number' OR
           (item->>'id') !~ '^-?[0-9]+$' OR (item->>'id')::numeric NOT BETWEEN -9223372036854775808 AND 9223372036854775807 OR
           EXISTS(SELECT 1 FROM jsonb_object_keys(item) k WHERE k NOT IN ('id','operations','expected_revision')) OR
           (item ? 'expected_revision' AND jsonb_typeof(item->'expected_revision')<>'string') THEN
            RAISE EXCEPTION 'invalid row request' USING ERRCODE='22023'; END IF;
        PERFORM splitjson._validate_operations(item->'operations');
    END LOOP;
    IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_changes) e GROUP BY (e->>'id')::bigint HAVING count(*)>1) THEN
        RAISE EXCEPTION 'duplicate row id' USING ERRCODE='22023'; END IF;
    FOR req IN SELECT value,ordinality::integer n FROM jsonb_array_elements(p_changes) WITH ORDINALITY ORDER BY (value->>'id')::bigint LOOP
        item:=req.value; row_id:=(item->>'id')::bigint; wrote:=false;
        SELECT q.hot_values,q.rev INTO hot,rev FROM splitjson._query_native(
            format('SELECT %s,row_revision FROM %s WHERE id=$1 FOR UPDATE',splitjson._hot_array(m.paths),m.storage_name),row_id,NULL,NULL,false)
            AS q(hot_values jsonb[],rev bigint);
        GET DIAGNOSTICS affected=ROW_COUNT;
        IF affected=0 THEN
            PERFORM splitjson._record('missing_rows');
            results:=results||jsonb_build_array(jsonb_build_object('request_no',req.n,'id',row_id,'updated',false,'revision',NULL));
            CONTINUE;
        END IF;
        IF item ? 'expected_revision' AND splitjson._token_revision(item->>'expected_revision',m.layout_epoch,row_id)<>rev THEN
            RAISE EXCEPTION 'stale revision token' USING ERRCODE='40001'; END IF;
        SELECT r.hot_values,r.touched,r.route INTO changed,touched,route FROM splitjson._operations_hot(m.paths,hot,item->'operations') r;
        IF route='hot-only' THEN
            PERFORM splitjson._record('hot_routes');
            IF changed IS DISTINCT FROM hot THEN
                SELECT string_agg(format('hot_%s=($2)[%s]',n,n),',' ORDER BY n) INTO assignments FROM (SELECT DISTINCT unnest(touched) n) t;
                SELECT q.rev INTO rev FROM splitjson._query_native(format('UPDATE %s SET %s WHERE id=$1 RETURNING row_revision',m.storage_name,assignments),row_id,changed,NULL,false) q(rev bigint);
                wrote:=true;
            END IF;
        ELSE
            PERFORM splitjson._record('repacks');
            SELECT q.doc INTO original FROM splitjson._query_native(format('SELECT splitjson.restore(cold,%s) FROM %s WHERE id=$1',splitjson._hot_array(m.paths),m.storage_name),row_id,NULL,NULL,false) q(doc jsonb);
            document:=splitjson._operations_doc(original,item->'operations');
            IF document IS DISTINCT FROM original THEN
                SELECT q.rev INTO rev FROM splitjson._query_native(format('UPDATE %s SET cold=splitjson.pack($3,%L::jsonb),%s WHERE id=$1 RETURNING row_revision',m.storage_name,m.paths,
                    (SELECT string_agg(format('hot_%s=($2)[%s]',n,n),',') FROM generate_series(1,jsonb_array_length(m.paths)) n)),row_id,splitjson.slots(document,m.paths),document,false) q(rev bigint);
                wrote:=true;
            END IF;
        END IF;
        IF wrote THEN PERFORM splitjson._record('changed_rows'); END IF;
        results:=results||jsonb_build_array(jsonb_build_object('request_no',req.n,'id',row_id,'updated',wrote,'revision',splitjson._token(m.layout_epoch,row_id,rev)));
    END LOOP;
    RETURN QUERY SELECT r.request_no,r.id,r.updated,r.revision FROM jsonb_to_recordset(results) r(request_no integer,id bigint,updated boolean,revision text) ORDER BY r.request_no;
END $$;

-- Preserve old API behavior; use native Datum parameters on common hot paths.
CREATE OR REPLACE FUNCTION splitjson.set_fields(p_table regclass,p_id bigint,p_updates jsonb,
                                     p_create_missing boolean DEFAULT true)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog, pg_temp
AS $$
DECLARE
    meta splitjson._tables%ROWTYPE;
    operation jsonb;
    path text[];
    relative text[];
    hot jsonb[];
    touched integer[] := '{}';
    slot integer;
    depth integer;
    all_hot boolean := true;
    affected bigint;
    assignments text;
    doc jsonb;
BEGIN
    IF p_id IS NULL OR p_updates IS NULL OR p_create_missing IS NULL OR jsonb_typeof(p_updates)<>'array' THEN
        RAISE EXCEPTION 'updates must be an array; arguments must not be NULL' USING ERRCODE='22023';
    END IF;
    IF jsonb_array_length(p_updates) NOT BETWEEN 1 AND 64 THEN
        RAISE EXCEPTION 'a batch must contain between 1 and 64 operations' USING ERRCODE='22023';
    END IF;
    FOR operation IN SELECT value FROM jsonb_array_elements(p_updates) LOOP
        IF jsonb_typeof(operation)<>'object' THEN
            RAISE EXCEPTION 'each operation must contain exactly path and value' USING ERRCODE='22023';
        END IF;
        IF (SELECT count(*) FROM jsonb_object_keys(operation))<>2 OR NOT operation ? 'path' OR NOT operation ? 'value' THEN
            RAISE EXCEPTION 'each operation must contain exactly path and value' USING ERRCODE='22023';
        END IF;
        IF jsonb_typeof(operation->'path')<>'array' OR
           EXISTS(SELECT 1 FROM jsonb_array_elements(operation->'path') e WHERE jsonb_typeof(e)<>'string') THEN
            RAISE EXCEPTION 'operation path must be an array of string segments' USING ERRCODE='22023';
        END IF;
        path := ARRAY(SELECT jsonb_array_elements_text(operation->'path'));
        PERFORM splitjson.assert_object_path('{}',path);
    END LOOP;
    meta := splitjson._lookup(p_table,'UPDATE');
    SELECT q.value INTO hot FROM splitjson._query_native(format('SELECT %s FROM %s WHERE id=$1 FOR UPDATE',splitjson._hot_array(meta.paths),meta.storage_name),p_id,NULL,NULL,false) AS q(value jsonb[]);
    GET DIAGNOSTICS affected=ROW_COUNT;
    IF affected=0 THEN RETURN false; END IF;
    FOR operation IN SELECT value FROM jsonb_array_elements(p_updates) LOOP
        path := ARRAY(SELECT jsonb_array_elements_text(operation->'path'));
        slot := splitjson._hot_route(meta.paths,path,hot);
        IF slot IS NULL THEN all_hot := false; EXIT; END IF;
        depth := jsonb_array_length(meta.paths->(slot-1));
        relative := path[depth+1:cardinality(path)];
        IF cardinality(relative)=0 THEN hot[slot] := operation->'value';
        ELSE hot[slot] := jsonb_set(hot[slot],relative,operation->'value',p_create_missing); END IF;
        touched := array_append(touched,slot);
    END LOOP;
    IF all_hot THEN
        PERFORM splitjson._record('hot_routes');
        SELECT string_agg(format('hot_%s=($2)[%s]',n,n),',' ORDER BY n) INTO assignments
            FROM (SELECT DISTINCT unnest(touched) AS n) t;
        PERFORM id FROM splitjson._query_native(format('UPDATE %s SET %s WHERE id=$1 RETURNING id',meta.storage_name,assignments),p_id,hot,NULL,false) AS q(id bigint);
        PERFORM splitjson._record('changed_rows'); RETURN true;
    END IF;
    SELECT q.value INTO doc FROM splitjson._query_native(format('SELECT splitjson.restore(cold,%s) FROM %s WHERE id=$1',splitjson._hot_array(meta.paths),meta.storage_name),p_id,NULL,NULL,false) AS q(value jsonb);
    FOR operation IN SELECT value FROM jsonb_array_elements(p_updates) LOOP
        path := ARRAY(SELECT jsonb_array_elements_text(operation->'path'));
        doc := jsonb_set(doc,path,operation->'value',p_create_missing);
    END LOOP;
    PERFORM splitjson._record('repacks'); PERFORM splitjson._record('changed_rows');
    RETURN splitjson._save(meta.storage_name,p_id,doc,meta.paths);
END $$;
CREATE OR REPLACE FUNCTION splitjson.increment_field(p_table regclass,p_id bigint,p_path text[],p_delta numeric DEFAULT 1)
RETURNS numeric LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog, pg_temp
AS $$
DECLARE meta splitjson._tables%ROWTYPE; hot jsonb[]; slot integer; relative text[]; value jsonb; doc jsonb; result numeric; affected bigint;
BEGIN
    IF p_id IS NULL OR p_path IS NULL OR p_delta IS NULL OR p_delta::text IN ('NaN','Infinity','-Infinity') THEN
        RAISE EXCEPTION 'arguments must not be NULL and delta must be finite' USING ERRCODE='22023';
    END IF;
    PERFORM splitjson.assert_object_path('{}',p_path);
    p_path := ARRAY(SELECT unnest(p_path));
    meta := splitjson._lookup(p_table,'UPDATE');
    SELECT q.value INTO hot FROM splitjson._query_native(format('SELECT %s FROM %s WHERE id=$1 FOR UPDATE',splitjson._hot_array(meta.paths),meta.storage_name),p_id,NULL,NULL,false) AS q(value jsonb[]);
    GET DIAGNOSTICS affected=ROW_COUNT;
    IF affected=0 THEN RETURN NULL; END IF;
    slot := splitjson._hot_route(meta.paths,p_path,hot);
    IF slot IS NOT NULL THEN
        relative := p_path[jsonb_array_length(meta.paths->(slot-1))+1:cardinality(p_path)];
        value := hot[slot] #> relative;
    ELSE
        SELECT q.value INTO doc FROM splitjson._query_native(format('SELECT splitjson.restore(cold,%s) FROM %s WHERE id=$1',splitjson._hot_array(meta.paths),meta.storage_name),p_id,NULL,NULL,false) AS q(value jsonb);
        value := doc #> p_path;
    END IF;
    IF value IS NULL OR jsonb_typeof(value)<>'number' THEN
        RAISE EXCEPTION 'increment target must be an existing JSON number' USING ERRCODE='22023';
    END IF;
    result := value::text::numeric+p_delta;
    IF slot IS NOT NULL THEN
        PERFORM splitjson._record('hot_routes');
        IF cardinality(relative)=0 THEN value := to_jsonb(result);
        ELSE value := jsonb_set(hot[slot],relative,to_jsonb(result),false); END IF;
        PERFORM id FROM splitjson._query_native(format('UPDATE %s SET hot_%s=$3 WHERE id=$1 RETURNING id',meta.storage_name,slot),p_id,NULL,value,false) AS q(id bigint);
    ELSE
        PERFORM splitjson._record('repacks');
        PERFORM splitjson._save(meta.storage_name,p_id,jsonb_set(doc,p_path,to_jsonb(result),false),meta.paths);
    END IF;
    PERFORM splitjson._record('changed_rows'); RETURN result;
END $$;
