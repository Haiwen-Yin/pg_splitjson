-- PG SplitJSON 0.4.0 diagnostics; Apache-2.0.
CREATE FUNCTION splitjson.explain_update(p_table regclass,p_id bigint,p_operations jsonb) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,pg_temp
AS $$
DECLARE m splitjson._tables%ROWTYPE; hot jsonb[]; route text; affected bigint;
BEGIN
    m:=splitjson._lookup(p_table,'SELECT');
    IF p_id IS NULL THEN RAISE EXCEPTION 'id must not be NULL' USING ERRCODE='22023'; END IF;
    -- Read permission and JSON UPDATE permission are checked without changing
    -- follower/fence state or requiring a write-capable transaction.
    IF NOT has_column_privilege(splitjson._caller(),p_table,'doc','UPDATE') THEN
        RAISE EXCEPTION 'UPDATE permission required' USING ERRCODE='42501'; END IF;
    PERFORM splitjson._validate_operations(p_operations);
    SELECT q.value INTO hot FROM splitjson._query_native(format('SELECT %s FROM %s WHERE id=$1',splitjson._hot_array(m.paths),m.storage_name),p_id,NULL,NULL,true) q(value jsonb[]);
    GET DIAGNOSTICS affected=ROW_COUNT;
    IF affected=0 THEN RETURN jsonb_build_object('visible',false,'route','unknown','reason','missing_or_hidden','advisory',true); END IF;
    SELECT r.route INTO route FROM splitjson._operations_hot(m.paths,hot,p_operations) r;
    RETURN jsonb_build_object('visible',true,'route',route,'reason',CASE WHEN route='hot-only' THEN 'existing_hot_slots' ELSE 'undeclared_or_missing_slot' END,
        'cold_read',false,'advisory',true,'write_blocked',m.follower_mode OR m.write_fenced);
END $$;

CREATE FUNCTION splitjson.session_stats(p_table regclass) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path=pg_catalog,pg_temp
AS $$ BEGIN PERFORM splitjson._lookup(p_table,'SELECT'); RETURN splitjson._session_stats(p_table,false); END $$;
CREATE FUNCTION splitjson.reset_session_stats(p_table regclass) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path=pg_catalog,pg_temp
AS $$ BEGIN PERFORM splitjson._lookup(p_table,'SELECT'); RETURN splitjson._session_stats(p_table,true); END $$;
