#!/usr/bin/env python3
"""Compare extension catalog definitions after fresh install and official upgrade."""
import sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from splitjson_libpq import Connection

# Public grants on old APIs intentionally differ after upgrade. Compare object
# definitions and the new APIs' ACLs separately, never process-specific OIDs.
queries={
    'functions':"""SELECT p.oid::regprocedure::text signature,pg_get_functiondef(p.oid) definition
        FROM pg_proc p JOIN pg_depend d ON d.classid='pg_proc'::regclass AND d.objid=p.oid
        JOIN pg_extension e ON e.oid=d.refobjid AND d.deptype='e'
        WHERE e.extname='pg_splitjson' ORDER BY 1""",
    'columns':"""SELECT c.relname,a.attnum,a.attname,format_type(a.atttypid,a.atttypmod) type,
        a.attnotnull,a.attidentity,a.attgenerated,pg_get_expr(ad.adbin,ad.adrelid) default_expr
        FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
        JOIN pg_attribute a ON a.attrelid=c.oid AND a.attnum>0 AND NOT a.attisdropped
        LEFT JOIN pg_attrdef ad ON ad.adrelid=c.oid AND ad.adnum=a.attnum
        WHERE n.nspname='splitjson' AND EXISTS(SELECT 1 FROM pg_depend d JOIN pg_extension e ON e.oid=d.refobjid
          WHERE d.classid='pg_class'::regclass AND d.objid=c.oid AND d.deptype='e' AND e.extname='pg_splitjson') ORDER BY 1,2""",
    'constraints':"""SELECT c.relname,k.conname,pg_get_constraintdef(k.oid) definition
        FROM pg_constraint k JOIN pg_class c ON c.oid=k.conrelid
        WHERE c.relnamespace='splitjson'::regnamespace ORDER BY 1,2""",
    'indexes':"""SELECT c.relname,pg_get_indexdef(i.indexrelid) definition
        FROM pg_index i JOIN pg_class c ON c.oid=i.indrelid
        WHERE c.relnamespace='splitjson'::regnamespace ORDER BY 1,2""",
    'events':"""SELECT evtname,evtevent,evtenabled,evtfoid::regprocedure::text function,evttags::text tags
        FROM pg_event_trigger t WHERE EXISTS(SELECT 1 FROM pg_depend d JOIN pg_extension e ON e.oid=d.refobjid
          WHERE d.classid='pg_event_trigger'::regclass AND d.objid=t.oid AND d.deptype='e' AND e.extname='pg_splitjson') ORDER BY 1""",
    'dump_configuration':"""SELECT c::regclass::text relation,e.extcondition[i] condition
        FROM pg_extension e,LATERAL unnest(e.extconfig) WITH ORDINALITY t(c,i)
        WHERE e.extname='pg_splitjson' AND EXISTS(SELECT 1 FROM pg_depend d
          WHERE d.classid='pg_class'::regclass AND d.objid=c AND d.refobjid=e.oid AND d.deptype='e') ORDER BY 1""",
    'new_api_acl':"""SELECT p.oid::regprocedure::text signature,
        jsonb_agg(jsonb_build_array(COALESCE(r.rolname,'PUBLIC'),a.privilege_type,a.is_grantable)
                  ORDER BY COALESCE(r.rolname,'PUBLIC'),a.privilege_type,a.is_grantable)::text acl
        FROM pg_proc p CROSS JOIN LATERAL aclexplode(COALESCE(p.proacl,acldefault('f',p.proowner))) a
        LEFT JOIN pg_roles r ON r.oid=a.grantee
        WHERE p.pronamespace='splitjson'::regnamespace AND p.proname IN
        ('update_rows','explain_update','session_stats','reset_session_stats','create_compound_index',
         'compound_index_ddl','register_compound_index','drop_compound_index','import_rows')
        AND r.rolname IS DISTINCT FROM 'upgrade040_writer' GROUP BY p.oid ORDER BY 1""",
}
with Connection() as admin:
    admin.execute('CREATE DATABASE fresh_catalog_040')
with Connection('dbname=fresh_catalog_040') as fresh,Connection('dbname=upgrade_040') as upgraded:
    fresh.execute("CREATE EXTENSION pg_splitjson VERSION '0.4.0'")
    # Exclude only the application grant deliberately made by upgrade_040.
    for name,sql in queries.items():
        a=fresh.execute(sql);b=upgraded.execute(sql)
        if a!=b:
            differences=[(x,y) for x,y in zip(a,b) if x!=y]
            raise AssertionError(name+' catalog mismatch: '+str((len(a),len(b),differences[:2])))
        print('PASS: fresh/upgrade '+name+' definitions match ('+str(len(a))+' objects)',flush=True)
print('0.4.0 fresh/upgrade catalog comparison passed.',flush=True)
