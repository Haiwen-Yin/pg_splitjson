-- Exclusive session ownership plus expiring, backend-bound fencing tokens.
-- A live expired owner keeps its advisory lock until release/disconnect; no
-- takeover can race an old COMMIT. Operators cancel the old backend first.
CREATE FUNCTION splitjson._runner_claim(p_task text,p_seconds integer DEFAULT 300) RETURNS text
LANGUAGE plpgsql VOLATILE SET search_path=pg_catalog,pg_temp
AS $$
DECLARE token text; lock_id bigint;
BEGIN
    IF p_task IS NULL OR octet_length(p_task)>512 OR p_task='' OR p_seconds IS NULL OR p_seconds NOT BETWEEN 1 AND 3600 THEN
        RAISE EXCEPTION 'invalid runner lease' USING ERRCODE='22023'; END IF;
    lock_id:=hashtextextended('pg_splitjson_runner:'||p_task,0);
    IF NOT pg_try_advisory_lock(lock_id) THEN RAISE EXCEPTION 'task has a live runner' USING ERRCODE='55006'; END IF;
    BEGIN
        IF EXISTS(SELECT 1 FROM splitjson._runner_leases WHERE task=p_task AND backend_pid=pg_backend_pid() AND expires>clock_timestamp()) THEN
            RAISE EXCEPTION 'task already held by this backend' USING ERRCODE='55006'; END IF;
        token:=gen_random_uuid()::text;
        INSERT INTO splitjson._runner_leases(task,token,backend_pid,expires) VALUES(p_task,token,pg_backend_pid(),clock_timestamp()+make_interval(secs=>p_seconds))
            ON CONFLICT(task) DO UPDATE SET token=EXCLUDED.token,backend_pid=EXCLUDED.backend_pid,expires=EXCLUDED.expires;
        RETURN token;
    EXCEPTION WHEN OTHERS THEN PERFORM pg_advisory_unlock(lock_id); RAISE; END;
END $$;

CREATE FUNCTION splitjson._runner_check(p_task text,p_token text,p_seconds integer DEFAULT 300) RETURNS void
LANGUAGE plpgsql VOLATILE SET search_path=pg_catalog,pg_temp
AS $$
BEGIN
    IF p_seconds IS NULL OR p_seconds NOT BETWEEN 1 AND 3600 THEN RAISE EXCEPTION 'invalid runner TTL' USING ERRCODE='22023'; END IF;
    UPDATE splitjson._runner_leases SET expires=clock_timestamp()+make_interval(secs=>p_seconds)
        WHERE task=p_task AND token=p_token AND backend_pid=pg_backend_pid() AND expires>clock_timestamp();
    IF NOT FOUND THEN RAISE EXCEPTION 'runner token is expired or no longer owns task' USING ERRCODE='55000'; END IF;
END $$;

CREATE FUNCTION splitjson._runner_release(p_task text,p_token text) RETURNS void
LANGUAGE plpgsql VOLATILE SET search_path=pg_catalog,pg_temp
AS $$
BEGIN
    DELETE FROM splitjson._runner_leases WHERE task=p_task AND token=p_token AND backend_pid=pg_backend_pid();
    IF FOUND THEN PERFORM pg_advisory_unlock(hashtextextended('pg_splitjson_runner:'||p_task,0)); END IF;
END $$;

CREATE FUNCTION splitjson._runner_ack(p_task text,p_token text,p_slot name,p_lsn pg_lsn,p_seconds integer DEFAULT 300) RETURNS void
LANGUAGE plpgsql VOLATILE SET search_path=pg_catalog,pg_temp
AS $$
BEGIN
    PERFORM splitjson._runner_check(p_task,p_token,p_seconds);
    IF NOT EXISTS(SELECT 1 FROM splitjson._jobs j WHERE p_task='migration:'||j.id AND j.slot_name=p_slot AND j.confirmed_lsn>=p_lsn AND splitjson._own_slot(j)) THEN
        RAISE EXCEPTION 'slot/progress ownership mismatch' USING ERRCODE='55000'; END IF;
    PERFORM pg_replication_slot_advance(p_slot,p_lsn);
END $$;

CREATE OR REPLACE FUNCTION splitjson.prepare_replica_manifest(p_manifest jsonb,p_target text,p_options jsonb DEFAULT '{}') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp
AS $$
DECLARE target regclass; tm splitjson._tables%ROWTYPE; old_storage text; source_storage text;
    old_revision_trigger text; new_revision_trigger text; source_fingerprint text;
BEGIN
    IF p_manifest IS NULL OR p_target IS NULL OR p_options IS NULL OR jsonb_typeof(p_options)<>'object' OR
       p_manifest->>'extension' IS DISTINCT FROM 'pg_splitjson' OR coalesce(p_manifest->>'version','') NOT IN ('0.3.0','0.4.0') OR
       p_manifest->>'storage' IS NULL OR p_manifest->>'mode' NOT IN ('heap','hash','range') OR
       jsonb_typeof(p_manifest->'paths')<>'array' OR jsonb_typeof(p_manifest->'business_columns')<>'object' OR
       EXISTS(SELECT 1 FROM jsonb_object_keys(p_options) k WHERE k NOT IN ('role_map','ignore_manual')) THEN
        RAISE EXCEPTION 'invalid replication manifest or options' USING ERRCODE='22023'; END IF;
    IF NOT has_schema_privilege(splitjson._caller(),(parse_ident(p_target,true))[1],'CREATE') THEN
        RAISE EXCEPTION 'target business schema CREATE permission required' USING ERRCODE='42501'; END IF;
    source_storage:=p_manifest->>'storage';
    IF source_storage !~ '^splitjson_storage\.s_[0-9]+$' THEN
        RAISE EXCEPTION 'manifest storage must be a qualified private relation' USING ERRCODE='22023'; END IF;
    IF to_regclass(source_storage) IS NOT NULL THEN
        RAISE EXCEPTION 'target private storage name is already occupied' USING ERRCODE='42710'; END IF;
    target:=splitjson._api_import_manifest(p_manifest,p_target,p_options);
    SELECT * INTO STRICT tm FROM splitjson._tables WHERE view_name=splitjson._qualified_name(target);
    old_storage:=tm.storage_name;
    IF old_storage<>source_storage THEN
        old_revision_trigger:=format('pg_splitjson_revision_%s',md5(old_storage));
        new_revision_trigger:=format('pg_splitjson_revision_%s',md5(source_storage));
        EXECUTE format('ALTER TABLE %s RENAME TO %I',old_storage,(parse_ident(source_storage,true))[2]);
        EXECUTE format('ALTER TRIGGER %I ON %s RENAME TO %I',old_revision_trigger,source_storage,new_revision_trigger);
        UPDATE splitjson._tables SET storage_name=source_storage,
            view_definition=splitjson._view_definition(target::regclass),
            storage_definition=splitjson._storage_definition(source_storage::regclass)
            WHERE view_name=tm.view_name;
    END IF;
    PERFORM splitjson._api_check_table(target,true);
    SELECT * INTO STRICT tm FROM splitjson._tables WHERE view_name=splitjson._qualified_name(target);
    IF tm.storage_definition IS DISTINCT FROM p_manifest->'storage_definition' THEN
        RAISE EXCEPTION 'replica physical column/type/collation fingerprint mismatch' USING ERRCODE='55000'; END IF;
    source_fingerprint:=splitjson._replication_fingerprint(tm);
    IF source_fingerprint IS DISTINCT FROM p_manifest->>'layout_fingerprint' THEN
        RAISE EXCEPTION 'source manifest fingerprint does not match the provisioned target' USING ERRCODE='55000'; END IF;
    INSERT INTO splitjson._replicas(view_name,source_view,publication_name,subscription_name,state,fingerprint,detail)
        VALUES(splitjson._qualified_name(target),p_manifest->>'view',NULL,NULL,'prepared',source_fingerprint,
               jsonb_build_object('source_storage',source_storage,'target_storage',source_storage,'manifest',p_manifest,'options',p_options))
        ON CONFLICT(view_name) DO UPDATE SET source_view=EXCLUDED.source_view,state='prepared',fingerprint=EXCLUDED.fingerprint,detail=EXCLUDED.detail;
    UPDATE splitjson._tables SET follower_mode=true WHERE view_name=splitjson._qualified_name(target);
    RETURN jsonb_build_object('source',p_manifest->>'view','target',splitjson._qualified_name(target),'storage',source_storage,
        'fingerprint',source_fingerprint,'state','prepared','publication_name',format('sj_rep_%s_pub',substr(md5(p_manifest->>'view'||splitjson._qualified_name(target)),1,20)),
        'subscription_name',format('sj_rep_%s_sub',substr(md5(p_manifest->>'view'||splitjson._qualified_name(target)),1,20)),'credentials',NULL);
END $$;

CREATE OR REPLACE FUNCTION splitjson.mark_migration_state(p_job bigint,p_state text,p_lsn pg_lsn DEFAULT NULL,p_detail jsonb DEFAULT '{}') RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp
AS $$
DECLARE j splitjson._jobs%ROWTYPE; m splitjson._tables%ROWTYPE;
BEGIN
    IF EXISTS(SELECT 1 FROM splitjson._runner_leases WHERE task='migration:'||p_job) AND NOT EXISTS(
        SELECT 1 FROM splitjson._runner_leases WHERE task='migration:'||p_job AND backend_pid=pg_backend_pid() AND expires>clock_timestamp()) THEN
        RAISE EXCEPTION 'task runner is expired or belongs to another backend' USING ERRCODE='55000'; END IF;
    SELECT * INTO STRICT j FROM splitjson._jobs WHERE id=p_job FOR UPDATE;
    SELECT * INTO STRICT m FROM splitjson._tables WHERE view_name=j.source_name;
    IF j.state IN ('completed','aborted') OR p_state IS NULL OR
       p_state NOT IN ('copying','catching_up','ready','failed') THEN RAISE EXCEPTION 'invalid migration transition' USING ERRCODE='55000'; END IF;
    IF p_state<>'failed' AND (j.source_epoch<>m.layout_epoch OR j.source_fingerprint<>splitjson._capture_fingerprint(m)) THEN
        RAISE EXCEPTION 'source layout/security fingerprint changed' USING ERRCODE='55000'; END IF;
    IF p_state='copying' AND (j.state<>'prepare' OR p_lsn IS NULL OR NOT splitjson._own_slot(j)) THEN
        RAISE EXCEPTION 'copying requires owned exported-snapshot slot handshake' USING ERRCODE='55000'; END IF;
    IF p_state IN ('catching_up','ready') AND (p_lsn IS NULL OR NOT splitjson._own_slot(j) OR
       NOT coalesce((p_detail->>'snapshot_complete')::boolean,(j.detail->>'snapshot_complete')::boolean,false)) THEN
        RAISE EXCEPTION 'replay requires complete snapshot state and owned slot' USING ERRCODE='55000'; END IF;
    IF p_lsn<j.confirmed_lsn THEN RAISE EXCEPTION 'migration progress cannot move backwards' USING ERRCODE='55000'; END IF;
    UPDATE splitjson._jobs SET state=p_state,start_lsn=CASE WHEN p_state='copying' THEN p_lsn ELSE start_lsn END,
        confirmed_lsn=coalesce(p_lsn,confirmed_lsn),ready_lsn=CASE WHEN p_state='ready' THEN p_lsn ELSE NULL END,
        error_state=CASE WHEN p_state='failed' THEN coalesce(p_detail->>'failure','replay failed; inspect native status') ELSE NULL END,
        detail=detail||coalesce(p_detail,'{}') WHERE id=p_job;
END $$;

CREATE OR REPLACE FUNCTION splitjson._sql_drop_guard() RETURNS event_trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog, pg_temp
AS $$
BEGIN
    IF to_regclass('splitjson._tables') IS NULL OR splitjson._ddl_scope() THEN RETURN; END IF;
    DELETE FROM splitjson._compound_indexes WHERE to_regclass(index_name) IS NULL;
    IF EXISTS(SELECT 1 FROM pg_event_trigger_dropped_objects() d JOIN splitjson._tables m
        ON format('%I.%I',d.schema_name,d.object_name) IN (m.view_name,m.storage_name)
        WHERE d.object_type IN ('table','view')) THEN
        RAISE EXCEPTION 'use splitjson.drop_table to remove managed relations' USING ERRCODE='55000';
    END IF;
END $$;

CREATE OR REPLACE FUNCTION splitjson.complete_migration(p_job bigint,p_final_lsn pg_lsn,p_writer_barrier boolean DEFAULT false) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp
AS $$
DECLARE j splitjson._jobs%ROWTYPE; source splitjson._tables%ROWTYPE; target splitjson._tables%ROWTYPE; equal_rows boolean; sc refcursor;tc refcursor;sr jsonb;tr jsonb;sf boolean;tf boolean;
BEGIN
    SELECT * INTO STRICT j FROM splitjson._jobs WHERE id=p_job FOR UPDATE;
    SELECT * INTO STRICT source FROM splitjson._tables WHERE view_name=j.source_name;
    SELECT * INTO STRICT target FROM splitjson._tables WHERE view_name=j.target_name;
    IF p_writer_barrier IS DISTINCT FROM true OR p_final_lsn IS NULL OR j.state<>'ready' OR
       NOT source.write_fenced OR source.fence_lsn IS NULL OR p_final_lsn<source.fence_lsn OR
       j.ready_lsn<p_final_lsn OR NOT splitjson._own_slot(j) OR
       NOT EXISTS(SELECT 1 FROM pg_replication_slots WHERE slot_name=j.slot_name AND confirmed_flush_lsn>=p_final_lsn) THEN
        RAISE EXCEPTION 'cutover requires native fence, complete replay and acknowledged final LSN' USING ERRCODE='55000'; END IF;
    EXECUTE format('LOCK TABLE %s IN ACCESS EXCLUSIVE MODE',source.storage_name);
    PERFORM splitjson._api_check_table(target.view_name::regclass,true);
    EXECUTE format('LOCK TABLE %s IN ACCESS EXCLUSIVE MODE',target.storage_name);
    OPEN sc FOR EXECUTE format('SELECT %s FROM %s ORDER BY id',splitjson._logical_row(source),source.storage_name);
    OPEN tc FOR EXECUTE format('SELECT %s FROM %s ORDER BY id',splitjson._logical_row(target),target.storage_name);
    equal_rows:=true;
    LOOP
        FETCH sc INTO sr;sf:=FOUND;FETCH tc INTO tr;tf:=FOUND;
        IF sf IS DISTINCT FROM tf OR (sf AND sr IS DISTINCT FROM tr) THEN equal_rows:=false;EXIT; END IF;
        EXIT WHEN NOT sf;
    END LOOP;
    CLOSE sc;CLOSE tc;
    IF equal_rows IS DISTINCT FROM true THEN RAISE EXCEPTION 'source and target logical rows differ at fence' USING ERRCODE='55000'; END IF;
    PERFORM pg_drop_replication_slot(j.slot_name);
    UPDATE splitjson._jobs SET state='completed',confirmed_lsn=p_final_lsn,ready_lsn=p_final_lsn WHERE id=p_job;
    PERFORM splitjson._api_reinitialize_table(target.view_name::regclass,'takeover');
    UPDATE splitjson._tables SET follower_mode=false WHERE view_name=target.view_name;
    DELETE FROM splitjson._migration_rows WHERE job_id=p_job;
    RETURN jsonb_build_object('job',p_job,'state','completed','source',source.view_name,'target',target.view_name,'final_lsn',p_final_lsn,'rows_equal',true,
        'source_retained',true,'source_fenced',true,'application_cutover','manual');
END $$;
