#!/usr/bin/env python3
"""Concurrent conflicts and ordered multi-row upsert checks."""
import json
import os
import sys
import threading
from concurrent.futures import ThreadPoolExecutor

sys.path.insert(0,os.path.join(os.path.dirname(__file__),'..','scripts'))
from splitjson_libpq import Connection,DatabaseError


def ok(value,label):
    if not value:
        raise AssertionError(label)
    print('PASS:',label,flush=True)


def scalar(db,sql,params=()):
    return next(iter(db.execute(sql,params)[0].values()))


with Connection() as admin:
    admin.execute("SELECT splitjson.create_table('public.upsert050_concurrent','[[\"n\"]]','{\"payload\":\"text\"}')")
    admin.execute("INSERT INTO upsert050_concurrent SELECT i,jsonb_build_object('n',0,'cold',repeat('x',4096)),'initial' FROM generate_series(1,8)i")
    barrier=threading.Barrier(4)

    def batch(worker):
        ids=list(range(8,0,-1)) if worker%2 else list(range(1,9))
        request=[{'id':row_id,'doc':{'n':worker+1,'worker':worker},'business':{'payload':f'{worker}-{row_id}'}} for row_id in ids]
        with Connection() as session:
            barrier.wait()
            rows=session.execute('SELECT * FROM splitjson.upsert_rows($1::regclass,$2::jsonb)',
                                 ['upsert050_concurrent',json.dumps(request)])
            return [row['id'] for row in rows]

    with ThreadPoolExecutor(max_workers=4) as workers:
        result_orders=list(workers.map(batch,range(4)))
    ok(all(order==[str(i) for i in (range(8,0,-1) if index%2 else range(1,9))]
           for index,order in enumerate(result_orders)),
       'concurrent batches return input order despite ascending conflict-lock order')
    ok(scalar(admin,"SELECT count(*)=8 AND bool_and(doc->>'worker' IS NOT NULL AND payload IS NOT NULL) FROM upsert050_concurrent")=='t',
       'concurrent same-ID upserts leave one complete document/business row per ID')
    ok(scalar(admin,"SELECT count(DISTINCT splitjson.row_revision('upsert050_concurrent',id))=8 FROM upsert050_concurrent")=='t',
       'all rows retain unique revision state after concurrent conflicts')
    admin.execute('SELECT splitjson.check_table($1::regclass,true)',['upsert050_concurrent'])

    # Fail a later row only after an earlier ID has acquired the unique key.
    admin.execute("SELECT splitjson.create_compound_index('upsert050_concurrent','upsert050_concurrent_unique','{\"keys\":[{\"column\":\"payload\"}],\"unique\":true}')")
    before=admin.execute("SELECT id,doc::text,payload,splitjson.row_revision('upsert050_concurrent',id) revision FROM upsert050_concurrent ORDER BY id")
    try:
        admin.execute("SELECT * FROM splitjson.upsert_rows('upsert050_concurrent',"
                      "'[{\"id\":1,\"doc\":{\"n\":999},\"business\":{\"payload\":\"rollback\"}},"
                      "{\"id\":2,\"doc\":{\"n\":999},\"business\":{\"payload\":\"rollback\"}}]')")
    except DatabaseError as error:
        ok(error.state=='23505','a later unique violation propagates its native SQLSTATE')
    else:
        raise AssertionError('expected unique conflict')
    after=admin.execute("SELECT id,doc::text,payload,splitjson.row_revision('upsert050_concurrent',id) revision FROM upsert050_concurrent ORDER BY id")
    ok(before==after,'a later failure rolls back earlier row data and revisions')

print('0.5.0 concurrent multi-row upsert assertions passed.',flush=True)
