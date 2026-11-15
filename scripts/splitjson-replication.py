#!/usr/bin/env python3
"""Same-layout native logical replication and verified takeover for PG18.

Run as the trusted extension installer on both endpoints. Native PostgreSQL
owns transport, transaction boundaries and TOAST handling. Credentials use a
libpq service/passfile and never enter manifests or reports.
"""
import argparse
import json
import re
import sys
import time
import uuid
from contextlib import contextmanager
from splitjson_runner import RunnerLease
from splitjson_stream import row_stream, equal_streams
from splitjson_libpq import Connection, DatabaseError, identifier, qualified


def literal(value): return "'" + value.replace("'", "''") + "'"
def value(db, sql, params=None):
    rows = db.execute(sql, params)
    return next(iter(rows[0].values())) if rows else None
def json_value(db, sql, params=None): return json.loads(value(db, sql, params) or 'null')
def lsn(raw):
    if not raw: return -1
    high, low = raw.split('/'); return (int(high, 16) << 32) + int(low, 16)
def configure(db):
    db.execute("SET DateStyle='ISO,YMD'; SET TimeZone='UTC'; SET IntervalStyle='postgres'; SET extra_float_digits=3; SET statement_timeout='30s'")


def record(db, table):
    rows = db.execute('SELECT * FROM splitjson._replicas WHERE view_name=splitjson._qualified_name($1::regclass)', [table])
    if len(rows) != 1: raise ValueError('registered replica is missing')
    rows[0]['detail'] = json.loads(rows[0]['detail']); return rows[0]


def private(db, name):
    parts = json.loads(value(db, 'SELECT to_json(parse_ident($1,true)) value', [name]))
    if len(parts) != 2 or parts[0] != 'splitjson_storage': raise ValueError('private relation name is invalid')
    return qualified(parts)


def prepare(source, target, table, target_table, copy=None, role_map=None):
    configure(source); configure(target)
    manifest = json_value(source, 'SELECT splitjson.replication_manifest($1::regclass,$2::jsonb)',
                          [table, json.dumps(copy or ['collation'])])
    return json_value(target, 'SELECT splitjson.prepare_replica_manifest($1::jsonb,$2,$3::jsonb)',
                      [json.dumps(manifest), target_table, json.dumps({'role_map': role_map or {}})])


def marker(db,kind,name):
    if kind=='table': return value(db,"SELECT obj_description(to_regclass($1),'pg_class')",[name])
    if kind=='publication': return value(db,"SELECT obj_description(oid,'pg_publication') FROM pg_publication WHERE pubname=$1",[name])
    return value(db,"SELECT coalesce(obj_description(oid,'pg_subscription'),shobj_description(oid,'pg_subscription')) FROM pg_subscription WHERE subname=$1 AND subdbid=(SELECT oid FROM pg_database WHERE datname=current_database())",[name])


@contextmanager
def endpoint_leases(source,target,table,target_table):
    source_name=value(source,'SELECT splitjson._qualified_name($1::regclass)',[table])
    target_name=value(target,'SELECT splitjson._qualified_name($1::regclass)',[target_table])
    with RunnerLease(source,'replica-source:'+source_name) as a, RunnerLease(target,'replica-target:'+target_name) as b:
        yield a,b


def start(source,target,table,target_table,source_conninfo,*,adopt_slot=False,phase_hook=None):
    configure(source);configure(target)
    if re.search(r'password\s*=|://[^/@]*:[^/@]*@',source_conninfo,re.I):
        raise ValueError('use a libpq service/passfile instead of a password in connection info')
    with endpoint_leases(source,target,table,target_table) as leases:
        return _start_owned(source,target,table,target_table,source_conninfo,adopt_slot,phase_hook,leases)


def _start_owned(source,target,table,target_table,source_conninfo,adopt_slot,phase_hook,leases):
    def checkpoint(phase):
        for lease in leases: lease.check()
        if phase_hook: phase_hook(phase)
    r=record(target,target_table);info=r['detail'];manifest=info['manifest']
    current=json_value(source,'SELECT splitjson.replication_manifest($1::regclass)',[table])
    if (current['layout_fingerprint'],current['publisher_systemid'],current['storage']) != (manifest['layout_fingerprint'],manifest['publisher_systemid'],manifest['storage']):
        raise ValueError('publisher changed since subscriber preparation')
    if r['state'] not in ('prepared','running'): raise ValueError('replica is not prepared/running')
    setup=info.get('setup')
    if not setup:
        nonce=uuid.uuid4().hex[:20]
        setup={'nonce':nonce,'phase':'intent'}
        info.update(publisher_systemid=manifest['publisher_systemid'],setup=setup,barrier_table='splitjson_storage.sj_barrier_'+nonce,slot_name='sj_rep_'+nonce+'_slot')
        target.execute('UPDATE splitjson._replicas SET publication_name=$2,subscription_name=$3,detail=$4::jsonb WHERE view_name=$1',
                       [r['view_name'],'sj_rep_'+nonce+'_pub','sj_rep_'+nonce+'_sub',json.dumps(info)])
        r=record(target,target_table)
    nonce=setup['nonce']
    if not re.fullmatch('[a-f0-9]{20}',nonce): raise ValueError('invalid registered setup nonce')
    publication='sj_rep_'+nonce+'_pub';subscription='sj_rep_'+nonce+'_sub';slot='sj_rep_'+nonce+'_slot';barrier='splitjson_storage.sj_barrier_'+nonce;owned='pg_splitjson:'+nonce
    if (r['publication_name'],r['subscription_name'],info['barrier_table'],info['slot_name'])!=(publication,subscription,barrier,slot): raise ValueError('setup ownership mismatch')
    checkpoint('intent')
    existing=source.execute('SELECT detail FROM splitjson._replicas WHERE view_name=$1',[current['view']])
    if existing:
        sr=record(source,table)
        if sr['detail'].get('setup',{}).get('nonce')!=nonce or sr['publication_name']!=publication: raise ValueError('source belongs to another replication task')
    else:
        fingerprint=value(source,'SELECT splitjson._capture_fingerprint(m) FROM splitjson._tables m WHERE view_name=$1',[current['view']])
        detail={'barrier_table':barrier,'slot_name':slot,'source_storage':manifest['storage'],'target_storage':info['target_storage'],'publisher_systemid':manifest['publisher_systemid'],'source_fingerprint':fingerprint,'setup':setup}
        source.execute("INSERT INTO splitjson._replicas(view_name,source_view,publication_name,subscription_name,state,fingerprint,detail) VALUES($1,$1,$2,$3,'publishing',$4,$5::jsonb)",[current['view'],publication,subscription,current['layout_fingerprint'],json.dumps(detail)])
    source.execute('BEGIN')
    try:
        if value(source,'SELECT to_regclass($1)::text',[barrier]) is None:
            source.execute('CREATE TABLE '+private(source,barrier)+'(id integer PRIMARY KEY CHECK(id=1),token text NOT NULL)')
            source.execute('SELECT splitjson._secure_relation($1::regclass)',[barrier])
            source.execute('COMMENT ON TABLE '+private(source,barrier)+' IS '+literal(owned))
        if marker(source,'table',barrier)!=owned: raise ValueError('publisher barrier is not task-owned')
        if not source.execute('SELECT 1 FROM pg_publication WHERE pubname=$1',[publication]):
            source.execute('CREATE PUBLICATION '+identifier(publication)+' FOR TABLE '+private(source,manifest['storage'])+','+private(source,barrier)+" WITH (publish_via_partition_root=true,publish='insert,update,delete')")
            source.execute('COMMENT ON PUBLICATION '+identifier(publication)+' IS '+literal(owned))
        if marker(source,'publication',publication)!=owned: raise ValueError('publication is not task-owned')
        published={x['rel'] for x in source.execute('SELECT prrelid::regclass::text rel FROM pg_publication_rel WHERE prpubid=(SELECT oid FROM pg_publication WHERE pubname=$1)',[publication])}
        if published!={manifest['storage'],barrier}: raise ValueError('publication membership drifted')
        source.execute('COMMIT')
    except BaseException: source.execute('ROLLBACK');raise
    checkpoint('publication')
    sr=record(source,table);slot_state=sr['detail'].get('slot_state')
    slots=source.execute('SELECT plugin,database,active,temporary FROM pg_replication_slots WHERE slot_name=$1',[slot])
    if slots:
        if slots[0]['plugin']!='pgoutput' or slots[0]['database']!=value(source,'SELECT current_database()') or slots[0]['temporary']!='f': raise ValueError('slot identity mismatch')
        if slot_state!='created' and not adopt_slot: raise ValueError('ambiguous slot creation; explicit recover --adopt-slot required')
    else:
        if slot_state=='created': raise ValueError('owned slot was lost; rebootstrap required')
        source.execute('UPDATE splitjson._replicas SET detail=detail||$2::jsonb WHERE view_name=$1',[current['view'],json.dumps({'slot_state':'intent'})])
        checkpoint('slot_intent')
        source.execute("SELECT * FROM pg_create_logical_replication_slot($1,'pgoutput')",[slot])
        checkpoint('slot_created_unrecorded')
    source.execute('UPDATE splitjson._replicas SET detail=detail||$2::jsonb WHERE view_name=$1',[current['view'],json.dumps({'slot_state':'created'})])
    checkpoint('slot')
    target.execute('BEGIN')
    try:
        if value(target,'SELECT to_regclass($1)::text',[barrier]) is None:
            target.execute('CREATE TABLE '+private(target,barrier)+'(id integer PRIMARY KEY CHECK(id=1),token text NOT NULL)')
            target.execute('SELECT splitjson._secure_relation($1::regclass)',[barrier]);target.execute('COMMENT ON TABLE '+private(target,barrier)+' IS '+literal(owned))
        if marker(target,'table',barrier)!=owned: raise ValueError('subscriber barrier is not task-owned')
        exists=target.execute('SELECT subslotname,subpublications FROM pg_subscription WHERE subname=$1 AND subdbid=(SELECT oid FROM pg_database WHERE datname=current_database())',[subscription])
        if not exists:
            # create_slot=false permits a transaction: subscription, ownership
            # marker and journal commit together, with native workers disabled.
            target.execute('CREATE SUBSCRIPTION '+identifier(subscription)+' CONNECTION '+literal(source_conninfo)+' PUBLICATION '+identifier(publication)+" WITH (copy_data=true,create_slot=false,enabled=false,slot_name="+literal(slot)+',streaming=off)')
            target.execute('COMMENT ON SUBSCRIPTION '+identifier(subscription)+' IS '+literal(owned))
        if marker(target,'subscription',subscription)!=owned or value(target,'SELECT subslotname FROM pg_subscription WHERE subname=$1',[subscription])!=slot: raise ValueError('subscription is not task-owned')
        target.execute("UPDATE splitjson._replicas SET detail=jsonb_set(detail,'{setup,phase}',$2::jsonb) WHERE view_name=$1",[r['view_name'],json.dumps('subscription')]);target.execute('COMMIT')
    except BaseException: target.execute('ROLLBACK');raise
    checkpoint('subscription')
    target.execute('BEGIN')
    try:
        target.execute('ALTER SUBSCRIPTION '+identifier(subscription)+' ENABLE')
        if record(target,target_table)['state']!='running': target.execute('SELECT splitjson.register_replica_subscription($1::regclass,$2::name,$3::name)',[target_table,subscription,publication])
        target.execute("UPDATE splitjson._replicas SET detail=jsonb_set(detail,'{setup,phase}',$2::jsonb) WHERE view_name=$1",[r['view_name'],json.dumps('running')]);target.execute('COMMIT')
    except BaseException: target.execute('ROLLBACK');raise
    checkpoint('running')
    return {'state':'running','source':current['view'],'target':r['view_name'],'publication':publication,'subscription':subscription,'slot':slot,'credentials':None}


def status(target, table, source=None):
    result = json_value(target, 'SELECT splitjson.replication_status($1::regclass)', [table])
    if result is None: return None
    if source:
        slot = result['detail'].get('slot_name')
        rows = source.execute('SELECT plugin,wal_status,invalidation_reason,active,confirmed_flush_lsn::text,restart_lsn::text,'
                              'pg_wal_lsn_diff(pg_current_wal_lsn(),restart_lsn)::text retained_bytes FROM pg_replication_slots WHERE slot_name=$1', [slot])
        result['publisher_slot'] = rows[0] if rows else None
        result['requires_rebootstrap'] = not rows or rows[0]['wal_status'] == 'lost' or rows[0]['plugin'] != 'pgoutput'
    return result


def wait_for(target, table, predicate, source=None, timeout=60):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        current = status(target, table, source)
        if current is None or current.get('requires_rebootstrap'): raise ValueError('subscription/retained WAL unavailable; rebootstrap required')
        if predicate(current): return current
        time.sleep(.1)
    raise ValueError('native replication did not reach required state in time')


def stop(target,table,timeout=60):
    name=value(target,'SELECT splitjson._qualified_name($1::regclass)',[table])
    with RunnerLease(target,'replica-target:'+name): return _stop_owned(target,table,timeout)


def _stop_owned(target, table, timeout=60):
    target.execute('SELECT splitjson.stop_replica($1::regclass)', [table])
    return wait_for(target, table, lambda s: s['subscription_enabled'] is False and s['active_workers'] == 0, timeout=timeout)


def resume(target,table):
    name=value(target,'SELECT splitjson._qualified_name($1::regclass)',[table])
    with RunnerLease(target,'replica-target:'+name): return _resume_owned(target,table)


def _resume_owned(target, table):
    r = record(target, table)
    if r['state'] != 'stopped' or not r['subscription_name']: raise ValueError('stopped registered subscription required')
    target.execute('ALTER SUBSCRIPTION ' + identifier(r['subscription_name']) + ' ENABLE')
    target.execute("UPDATE splitjson._replicas SET state='running',detail=detail-'fence' WHERE view_name=$1", [r['view_name']])
    return {'state': 'running', 'target': r['view_name']}


def logical_rows(db,table):
    return row_stream(db,table)


def takeover(source,target,table,target_table,timeout=60):
    with endpoint_leases(source,target,table,target_table):
        return _takeover_owned(source,target,table,target_table,timeout)


def _takeover_owned(source, target, table, target_table, timeout=60):
    configure(source); configure(target); r = record(target, target_table); info = r['detail']; sr = record(source, table)
    if sr['publication_name'] != r['publication_name'] or sr['detail'].get('barrier_table') != info.get('barrier_table'):
        raise ValueError('publisher/subscriber ownership mismatch')
    wait_for(target, target_table, lambda s: s['synced'] is True, source, timeout)
    token = uuid.uuid4().hex
    source.execute('BEGIN')
    try:
        fence = value(source, 'SELECT splitjson.fence_writes($1::regclass,true)', [table])
        source.execute('INSERT INTO ' + private(source, info['barrier_table']) + ' VALUES(1,$1) ON CONFLICT(id) DO UPDATE SET token=EXCLUDED.token', [token])
        source.execute('COMMIT')
    except BaseException:
        source.execute('ROLLBACK'); raise
    def reached(s):
        marker = value(target, 'SELECT token FROM ' + private(target, info['barrier_table']) + ' WHERE id=1')
        return marker == token and s['synced'] is True and lsn(s.get('target_confirmed_lsn')) >= lsn(fence)
    wait_for(target, target_table, reached, source, timeout)
    stop(target, target_table, timeout)
    source.execute('BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY');target.execute('BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY')
    try:
        if not equal_streams(logical_rows(source,table),logical_rows(target,target_table)): raise ValueError('logical rows differ at final fence')
        source.execute('COMMIT');target.execute('COMMIT')
    except BaseException: source.execute('ROLLBACK');target.execute('ROLLBACK');raise
    target.execute('UPDATE splitjson._replicas SET final_lsn=$2::pg_lsn,detail=detail||$3::jsonb WHERE view_name=$1',
                   [r['view_name'], fence, json.dumps({'fence': {'token': token, 'lsn': fence, 'rows_equal': True, 'publisher_systemid': info['publisher_systemid']}})])
    return json_value(target, 'SELECT splitjson.takeover_replica($1::regclass,$2::pg_lsn,true)', [target_table, fence])


def detach(source,target,table,target_table,timeout=60):
    """Idempotent cleanup of journalled/marked resources; never unfence source."""
    configure(source);configure(target)
    with endpoint_leases(source,target,table,target_table) as leases:
        r=record(target,target_table);sr=record(source,table);info=r['detail'];nonce=info.get('setup',{}).get('nonce')
        if not nonce or not re.fullmatch('[a-f0-9]{20}',nonce) or sr['detail'].get('setup',{}).get('nonce')!=nonce:
            raise ValueError('registered setup ownership is required')
        owned='pg_splitjson:'+nonce;subscription='sj_rep_'+nonce+'_sub';publication='sj_rep_'+nonce+'_pub';slot='sj_rep_'+nonce+'_slot';barrier='splitjson_storage.sj_barrier_'+nonce
        if (r['subscription_name'],sr['publication_name'],info.get('barrier_table'),sr['detail'].get('slot_name'))!=(subscription,publication,barrier,slot): raise ValueError('journalled names drifted')
        target.execute("UPDATE splitjson._replicas SET detail=jsonb_set(detail,'{setup,phase}',$2::jsonb) WHERE view_name=$1",[r['view_name'],json.dumps('cleanup')])
        if target.execute('SELECT 1 FROM pg_subscription WHERE subname=$1 AND subdbid=(SELECT oid FROM pg_database WHERE datname=current_database())',[subscription]):
            if marker(target,'subscription',subscription)!=owned: raise ValueError('refuse to remove unowned subscription')
            stop(target,target_table,timeout)
            target.execute('ALTER SUBSCRIPTION '+identifier(subscription)+' SET (slot_name=NONE)')
            target.execute('DROP SUBSCRIPTION '+identifier(subscription))
        for lease in leases: lease.check()
        slots=source.execute('SELECT plugin,database,active,temporary FROM pg_replication_slots WHERE slot_name=$1',[slot])
        if slots:
            if sr['detail'].get('slot_state')!='created' or slots[0]['plugin']!='pgoutput' or slots[0]['database']!=value(source,'SELECT current_database()') or slots[0]['active']!='f' or slots[0]['temporary']!='f':
                raise ValueError('slot ownership/activity requires explicit review')
            source.execute('SELECT pg_drop_replication_slot($1)',[slot])
        if source.execute('SELECT 1 FROM pg_publication WHERE pubname=$1',[publication]):
            if marker(source,'publication',publication)!=owned: raise ValueError('refuse to remove unowned publication')
            source.execute('DROP PUBLICATION '+identifier(publication))
        for db in (target,source):
            if value(db,'SELECT to_regclass($1)::text',[barrier]) is not None:
                if marker(db,'table',barrier)!=owned: raise ValueError('refuse to remove unowned barrier')
                db.execute('DROP TABLE '+private(db,barrier))
        target.execute("UPDATE splitjson._replicas SET state=CASE WHEN state='promoted' OR $2::boolean THEN 'promoted' ELSE 'detached' END,detail=jsonb_set(detail,'{setup,phase}',$3::jsonb) WHERE view_name=$1",[r['view_name'],str(r['state']=='promoted'),json.dumps('cleaned')])
        source.execute("UPDATE splitjson._replicas SET state='detached',detail=jsonb_set(detail,'{setup,phase}',$2::jsonb) WHERE view_name=$1",[sr['view_name'],json.dumps('cleaned')])
        return {'state':'detached','target':r['view_name'],'source_retained':True,'source_fence_unchanged':True,'target_follower_unchanged':True}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=('prepare','start','recover','detach','status','stop','resume','takeover'))
    parser.add_argument('--source-service'); parser.add_argument('--source'); parser.add_argument('--target', required=True)
    parser.add_argument('--adopt-slot',action='store_true',help='recover only: explicitly adopt the journalled ambiguous pgoutput slot');parser.add_argument('--copy', default='collation'); parser.add_argument('--role-map', default='{}'); parser.add_argument('--timeout', type=int, default=60)
    args = parser.parse_args()
    if args.command not in ('status', 'stop', 'resume') and (not args.source_service or not args.source): parser.error('this command requires --source-service and --source')
    if args.source_service and not re.fullmatch(r'[A-Za-z0-9_.-]+', args.source_service): parser.error('invalid libpq service name')
    try:
        with Connection() as target:
            if args.command == 'stop': output = stop(target, args.target, args.timeout)
            elif args.command == 'resume': output = resume(target, args.target)
            elif not args.source_service: output = status(target, args.target)
            else:
                with Connection('service=' + args.source_service) as source:
                    if args.command == 'prepare': output = prepare(source, target, args.source, args.target, args.copy.split(',') if args.copy else [], json.loads(args.role_map))
                    elif args.command in ('start','recover'): output=start(source,target,args.source,args.target,'service='+args.source_service,adopt_slot=args.command=='recover' and args.adopt_slot)
                    elif args.command=='detach': output=detach(source,target,args.source,args.target,args.timeout)
                    elif args.command == 'status': output = status(target, args.target, source)
                    else: output = takeover(source, target, args.source, args.target, args.timeout)
        print(json.dumps(output, sort_keys=True))
    except (DatabaseError, ValueError, OSError):
        print('Replication preconditions/native progress failed; inspect registered status. No connection settings are logged.', file=sys.stderr); return 1
    return 0


if __name__ == '__main__': sys.exit(main())
