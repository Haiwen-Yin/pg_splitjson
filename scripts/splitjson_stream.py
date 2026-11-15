#!/usr/bin/env python3
"""Shared ordered native-row streaming through the public business view."""
import json
from contextlib import closing
from splitjson_libpq import identifier, qualified
from splitjson_json import loads

DEFAULT_ROW_BYTES=8*1024*1024


def row_stream(db, table, subset=False, max_row_bytes=DEFAULT_ROW_BYTES):
    # export_manifest validates all column permissions and full/subset RLS
    # authorization and takes an ACCESS SHARE lock in this transaction.
    manifest=loads(db.execute('SELECT splitjson.export_manifest($1::regclass,$2::boolean) m',[table,str(subset)])[0]['m'])
    names=json.loads(db.execute('SELECT to_json(parse_ident($1,true)) n',[manifest['view']])[0]['n'])
    pairs=[]
    for key in sorted(manifest['business_columns']):
        pairs += ["'"+key.replace("'","''")+"'",identifier(key)+'::text']
    sql="SELECT jsonb_build_object('id',id::text,'doc',doc,'business',jsonb_build_object("+','.join(pairs)+"))::text AS row FROM "+qualified(names)+' ORDER BY id'
    with closing(db.iterate(sql,max_row_bytes=max_row_bytes)) as rows:
        for row in rows: yield row['row']


def equal_streams(left, right):
    """Exact JSON numeric equality, preserving SQL NULL business values."""
    end=object()
    with closing(left),closing(right):
        while True:
            a=next(left,end); b=next(right,end)
            if a is end or b is end: return a is end and b is end
            if loads(a)!=loads(b): return False
