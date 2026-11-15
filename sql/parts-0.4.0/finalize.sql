-- Deny default grants on every new private implementation and API. Existing
-- public grants are preserved; grant_access is the explicit upgrade opt-in.
DO $$ DECLARE signature text; grantee text; BEGIN
    FOR signature,grantee IN SELECT p.oid::regprocedure::text,
        CASE WHEN a.grantee=0 THEN 'PUBLIC' ELSE quote_ident(r.rolname) END
        FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
        LEFT JOIN pg_roles r ON r.oid=a.grantee JOIN pg_depend d ON d.classid='pg_proc'::regclass AND d.objid=p.oid AND d.deptype='e'
        JOIN pg_extension e ON e.oid=d.refobjid AND d.refclassid='pg_extension'::regclass
        WHERE e.extname='pg_splitjson' AND a.grantee<>p.proowner AND
        (left(p.proname,1)='_' OR p.proname IN ('update_rows','explain_update','session_stats','reset_session_stats',
          'create_compound_index','compound_index_ddl','register_compound_index','drop_compound_index','import_rows'))
    LOOP EXECUTE format('REVOKE ALL ON FUNCTION %s FROM %s CASCADE',signature,grantee); END LOOP;
    PERFORM splitjson._secure_relation('splitjson._compound_indexes');
    PERFORM splitjson._secure_relation('splitjson._runner_leases');
END $$;
ALTER EVENT TRIGGER splitjson_ddl_end ENABLE;
ALTER EVENT TRIGGER splitjson_sql_drop ENABLE;
