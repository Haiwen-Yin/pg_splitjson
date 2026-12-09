-- PG SplitJSON 0.5.0 grants; Apache-2.0.
CREATE OR REPLACE FUNCTION splitjson.grant_access(p_table regclass,p_role regrole,p_mode text)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog,pg_temp
AS $$
DECLARE m splitjson._tables%ROWTYPE; role_name name;
BEGIN
    m:=splitjson._lookup(p_table,'SELECT'); PERFORM splitjson._assert_idle(p_table);
    SELECT rolname INTO role_name FROM pg_roles WHERE oid=p_role;
    IF role_name IS NULL OR p_mode IS NULL OR p_mode NOT IN ('read','write') THEN
        RAISE EXCEPTION 'use an existing role and mode read or write' USING ERRCODE='22023'; END IF;
    EXECUTE format('GRANT USAGE ON SCHEMA splitjson,%I TO %I',(parse_ident(m.view_name,true))[1],role_name);
    EXECUTE format('GRANT SELECT ON %s TO %I',m.view_name,role_name);
    EXECUTE format('GRANT EXECUTE ON FUNCTION splitjson.session_stats(regclass),splitjson.reset_session_stats(regclass),splitjson.get_field(regclass,bigint,text[]),splitjson.find_ids(regclass,text[],jsonb),splitjson.row_revision(regclass,bigint),splitjson.find_ids_range(regclass,text[],text,jsonb,jsonb,boolean,boolean,name) TO %I',role_name);
    IF p_mode='write' THEN
        EXECUTE format('GRANT INSERT,UPDATE,DELETE ON %s TO %I',m.view_name,role_name);
        EXECUTE format('GRANT EXECUTE ON FUNCTION splitjson.update_rows(regclass,jsonb),splitjson.upsert_rows(regclass,jsonb),splitjson.explain_update(regclass,bigint,jsonb),splitjson.set_field(regclass,bigint,text[],jsonb,boolean),splitjson.set_fields(regclass,bigint,jsonb,boolean),splitjson.delete_field(regclass,bigint,text[]),splitjson.increment_field(regclass,bigint,text[],numeric),splitjson.set_fields_if_revision(regclass,bigint,text,jsonb,boolean),splitjson.apply_patch(regclass,bigint,jsonb,text),splitjson.merge_patch(regclass,bigint,jsonb,text),splitjson.upsert_document(regclass,bigint,jsonb,jsonb) TO %I',role_name);
    END IF;
END $$;

DO $$ DECLARE signature text; grantee text; BEGIN
    FOR signature,grantee IN
        SELECT p.oid::regprocedure::text,
               CASE WHEN a.grantee=0 THEN 'PUBLIC' ELSE quote_ident(r.rolname) END
        FROM pg_proc p
        CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
        LEFT JOIN pg_roles r ON r.oid=a.grantee
        JOIN pg_depend d ON d.classid='pg_proc'::regclass AND d.objid=p.oid AND d.deptype='e'
        JOIN pg_extension e ON e.oid=d.refobjid AND d.refclassid='pg_extension'::regclass
        WHERE e.extname='pg_splitjson' AND a.grantee<>p.proowner
          AND (left(p.proname,1)='_' OR p.proname='upsert_rows')
    LOOP
        EXECUTE format('REVOKE ALL ON FUNCTION %s FROM %s CASCADE',signature,grantee);
    END LOOP;
END $$;

ALTER EVENT TRIGGER splitjson_ddl_end ENABLE;
ALTER EVENT TRIGGER splitjson_sql_drop ENABLE;
