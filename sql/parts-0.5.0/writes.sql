-- PG SplitJSON 0.5.0 multi-row upsert; Apache-2.0.
CREATE FUNCTION splitjson._upsert_one(p_meta splitjson._tables,p_table regclass,
                                      p_id bigint,p_doc jsonb,p_business jsonb)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp
AS $$
DECLARE
    columns text:='id,cold';
    values_sql text:='$1,$2';
    updates text:='cold=EXCLUDED.cold';
    parameter_types regtype[]:=ARRAY['bigint','splitjson.cold','jsonb[]','jsonb']::regtype[];
    parameter_values text[];
    key text;
    number integer;
    hot_values jsonb[];
    packed splitjson.cold;
    revision bigint;
BEGIN
    IF p_id IS NULL OR p_doc IS NULL OR p_business IS NULL OR jsonb_typeof(p_business)<>'object' THEN
        RAISE EXCEPTION 'id, document and business object must be non-NULL' USING ERRCODE='22023';
    END IF;
    IF NOT has_column_privilege(splitjson._caller(),p_table,'id','INSERT') THEN
        RAISE EXCEPTION 'id INSERT permission required' USING ERRCODE='42501';
    END IF;
    FOR key IN SELECT jsonb_object_keys(p_business) LOOP
        IF NOT (p_meta.business_columns ? key) THEN
            RAISE EXCEPTION 'unknown business column: %',key USING ERRCODE='22023';
        END IF;
    END LOOP;
    number:=0;
    FOR key IN SELECT e.key FROM jsonb_each_text(p_meta.business_columns) AS e(key,value) ORDER BY e.key COLLATE "C" LOOP
        number:=number+1;
        IF p_business ? key THEN
            IF NOT has_column_privilege(splitjson._caller(),p_table,key,'INSERT') OR
               NOT has_column_privilege(splitjson._caller(),p_table,key,'UPDATE') THEN
                RAISE EXCEPTION 'business INSERT/UPDATE permission required' USING ERRCODE='42501';
            END IF;
            columns:=columns||format(',extra_%s',number);
            values_sql:=values_sql||format(',((jsonb_populate_record(NULL::%s,$4)).%I)',p_meta.view_name,key);
            updates:=updates||format(',extra_%s=EXCLUDED.extra_%s',number,number);
        END IF;
    END LOOP;
    FOR number IN 1..jsonb_array_length(p_meta.paths) LOOP
        columns:=columns||format(',hot_%s',number);
        values_sql:=values_sql||format(',$3[%s]',number);
        updates:=updates||format(',hot_%s=EXCLUDED.hot_%s',number,number);
    END LOOP;
    -- Keep physical column order irrelevant while preserving native typed
    -- business values and caller policy checks in the storage INSERT.
    packed:=splitjson.pack(p_doc,p_meta.paths);
    hot_values:=splitjson.slots(p_doc,p_meta.paths);
    parameter_values:=ARRAY[p_id::text,packed::text,hot_values::text,p_business::text];
    PERFORM splitjson._lookup(p_table,'UPDATE');
    SELECT q.rev INTO revision FROM splitjson._query(
        format('INSERT INTO %s(%s) VALUES(%s) ON CONFLICT(id) DO UPDATE SET %s RETURNING row_revision',
               p_meta.storage_name,columns,values_sql,updates),
        parameter_types,parameter_values,false) AS q(rev bigint);
    RETURN revision;
END $$;
REVOKE ALL ON FUNCTION splitjson._upsert_one(splitjson._tables,regclass,bigint,jsonb,jsonb) FROM PUBLIC;

CREATE OR REPLACE FUNCTION splitjson._api_upsert_document(p_table regclass,p_id bigint,p_doc jsonb,p_business jsonb DEFAULT '{}')
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp
AS $$
DECLARE m splitjson._tables%ROWTYPE; revision bigint;
BEGIN
    m:=splitjson._lookup(p_table,'INSERT');
    PERFORM splitjson._lookup(p_table,'UPDATE');
    revision:=splitjson._upsert_one(m,p_table,p_id,p_doc,p_business);
    RETURN splitjson._token(m.layout_epoch,p_id,revision);
END $$;

CREATE FUNCTION splitjson._api_upsert_rows(p_table regclass,p_rows jsonb)
RETURNS TABLE(request_no integer,id bigint,revision text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp
AS $$
DECLARE
    meta splitjson._tables%ROWTYPE;
    item jsonb;
    business_key text;
    req record;
    row_id bigint;
    row_revision text;
    results jsonb:='[]'::jsonb;
BEGIN
    meta:=splitjson._lookup(p_table,'INSERT');
    PERFORM splitjson._lookup(p_table,'UPDATE');

    IF p_rows IS NULL OR jsonb_typeof(p_rows)<>'array' THEN
        RAISE EXCEPTION 'rows must be a JSON array' USING ERRCODE='22023';
    END IF;
    IF jsonb_array_length(p_rows)>1000 OR octet_length(p_rows::text)>16777216 THEN
        RAISE EXCEPTION 'request must contain 0 to 1000 rows and fit 16 MiB' USING ERRCODE='22023';
    END IF;

    FOR item IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
        IF jsonb_typeof(item)<>'object' THEN
            RAISE EXCEPTION 'each row requires an integer id and doc with optional business object' USING ERRCODE='22023';
        END IF;
        IF jsonb_typeof(item->'id') IS DISTINCT FROM 'number' OR
           (item->>'id') !~ '^-?[0-9]+$' THEN
            RAISE EXCEPTION 'row id must be an integer' USING ERRCODE='22023';
        END IF;
        IF (item->>'id')::numeric NOT BETWEEN -9223372036854775808 AND 9223372036854775807 THEN
            RAISE EXCEPTION 'row id is outside the bigint range' USING ERRCODE='22023';
        END IF;
        IF NOT (item ? 'doc') OR
           (item ? 'business' AND jsonb_typeof(item->'business')<>'object') OR
           EXISTS(SELECT 1 FROM jsonb_object_keys(item) AS k WHERE k NOT IN ('id','doc','business')) THEN
            RAISE EXCEPTION 'row requires doc and accepts only optional business object' USING ERRCODE='22023';
        END IF;
        IF item ? 'business' THEN
            FOR business_key IN SELECT jsonb_object_keys(item->'business') LOOP
                IF NOT (meta.business_columns ? business_key) THEN
                    RAISE EXCEPTION 'unknown business column: %',business_key USING ERRCODE='22023';
                END IF;
            END LOOP;
        END IF;
    END LOOP;

    IF EXISTS(
        SELECT 1
        FROM jsonb_array_elements(p_rows) AS e(value)
        GROUP BY (e.value->>'id')::bigint
        HAVING count(*)>1
    ) THEN
        RAISE EXCEPTION 'duplicate row id' USING ERRCODE='22023';
    END IF;

    FOR req IN
        SELECT value,ordinality::integer AS n
        FROM jsonb_array_elements(p_rows) WITH ORDINALITY
        ORDER BY (value->>'id')::bigint
    LOOP
        item:=req.value;
        row_id:=(item->>'id')::bigint;
        row_revision:=splitjson._token(meta.layout_epoch,row_id,splitjson._upsert_one(
            meta,p_table,row_id,item->'doc',coalesce(item->'business','{}'::jsonb)));
        results:=results||jsonb_build_array(jsonb_build_object(
            'request_no',req.n,'id',row_id,'revision',row_revision));
    END LOOP;

    RETURN QUERY
    SELECT r.request_no,r.id,r.revision
    FROM jsonb_to_recordset(results) AS r(request_no integer,id bigint,revision text)
    ORDER BY r.request_no;
END $$;
REVOKE ALL ON FUNCTION splitjson._api_upsert_rows(regclass,jsonb) FROM PUBLIC;

CREATE FUNCTION splitjson.upsert_rows(p_table regclass,p_rows jsonb)
RETURNS TABLE(request_no integer,id bigint,revision text)
LANGUAGE C VOLATILE SECURITY INVOKER SET search_path=pg_catalog,pg_temp
AS 'MODULE_PATHNAME','pg_splitjson_data_entry';
