#!/usr/bin/env python3
"""Bounded snapshot JSONL export and transactional batch import.
Connection settings use libpq environment/service. No credentials or DDL are
included in exports. Memory holds a bounded batch plus one native result row.
"""
import argparse
import hashlib
import os
import sys
from pathlib import Path
from splitjson_libpq import Connection, DatabaseError
from splitjson_json import loads, dumps
from splitjson_stream import row_stream, DEFAULT_ROW_BYTES


def canonical(value): return (dumps(value)+'\n').encode('utf-8')
def configure(db):
    db.execute("SET DateStyle='ISO,YMD'; SET TimeZone='UTC'; SET IntervalStyle='postgres'; SET extra_float_digits=3")


def export_relation(db, relation, path, subset=False, copy=(), max_row_bytes=DEFAULT_ROW_BYTES):
    configure(db); db.execute('BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY')
    created=False
    try:
        manifest=loads(db.execute('SELECT splitjson.export_manifest($1::regclass,$2::boolean,$3::jsonb) m',[relation,str(subset),dumps(list(copy))])[0]['m'])
        with os.fdopen(os.open(path,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600),'wb') as out:
            created=True; digest=hashlib.sha256(); count=0
            line=canonical({'manifest':manifest}); digest.update(line); out.write(line)
            for raw in row_stream(db,relation,subset,max_row_bytes):
                # Keep the server JSON text intact, including arbitrary numeric
                # precision. This is a JSONL envelope, not executable SQL.
                line=('{"row":'+raw+'}\n').encode('utf-8'); digest.update(line); out.write(line); count+=1
            out.write(canonical({'footer':{'rows':count,'sha256':digest.hexdigest()}}));out.flush();os.fsync(out.fileno())
        db.execute('COMMIT'); return count
    except BaseException:
        db.execute('ROLLBACK')
        if created:
            try: Path(path).unlink()
            except FileNotFoundError: pass
        raise


def records(source,max_row_bytes):
    while True:
        line=source.readline(max_row_bytes+1)
        if not line: return
        if len(line)>max_row_bytes or not line.endswith(b'\n'): raise ValueError('invalid/oversize JSONL line')
        yield line,loads(line)


def scan(source,max_row_bytes,emit=None):
    digest=hashlib.sha256(); manifest=None; count=0; footer=None
    for line,item in records(source,max_row_bytes):
        if not isinstance(item,dict) or footer is not None: raise ValueError('invalid JSONL record')
        if set(item)=={'footer'}: footer=item['footer']; continue
        digest.update(line)
        if manifest is None:
            if set(item)!={'manifest'}: raise ValueError('missing manifest')
            manifest=item['manifest']
        elif set(item)=={'row'}:
            if emit: emit(item['row'])
            count+=1
        else: raise ValueError('invalid row record')
    if not isinstance(footer,dict) or footer.get('rows')!=count or footer.get('sha256')!=digest.hexdigest():
        raise ValueError('export checksum/count mismatch')
    return manifest,count,digest.hexdigest()


def import_relation(db,target,path,options=None,batch_rows=128,batch_bytes=4*1024*1024,max_row_bytes=DEFAULT_ROW_BYTES):
    if not 1<=batch_rows<=128 or not 1<=batch_bytes<=4*1024*1024: raise ValueError('invalid import batch limits')
    # One file descriptor for both passes. Revalidate the exact imported bytes
    # before COMMIT, catching concurrent in-place edits as well as path swaps.
    with open(path,'rb') as source:
        manifest,count,digest=scan(source,max_row_bytes)
        configure(db); db.execute('BEGIN')
        try:
            db.execute('SELECT splitjson.import_manifest($1::jsonb,$2,$3::jsonb)',[dumps(manifest),target,dumps(options or {})])
            batch=[]; size=2
            def flush():
                nonlocal batch,size
                if batch:
                    db.execute('SELECT splitjson.import_rows($1::regclass,$2::jsonb)',[target,'['+','.join(batch)+']'])
                    batch=[];size=2
            def emit(row):
                nonlocal size
                encoded=dumps(row); length=len(encoded.encode('utf-8'))+1
                if batch and (len(batch)>=batch_rows or size+length>batch_bytes): flush()
                batch.append(encoded);size+=length
                if size>=batch_bytes: flush()
            source.seek(0); other,actual,checksum=scan(source,max_row_bytes,emit);flush()
            if actual!=count or checksum!=digest or other!=manifest: raise ValueError('file changed during import')
            db.execute('SELECT splitjson.check_table($1::regclass,true)',[target]);db.execute('COMMIT'); return count
        except BaseException: db.execute('ROLLBACK'); raise


def main():
    parser=argparse.ArgumentParser(description=__doc__); sub=parser.add_subparsers(dest='command')
    exp=sub.add_parser('export');exp.add_argument('--relation',required=True);exp.add_argument('--output',required=True);exp.add_argument('--subset',action='store_true');exp.add_argument('--copy',default='')
    imp=sub.add_parser('import');imp.add_argument('--target',required=True);imp.add_argument('--input',required=True);imp.add_argument('--options',default='{}');imp.add_argument('--batch-rows',type=int,default=128);imp.add_argument('--batch-bytes',type=int,default=4*1024*1024)
    for command in (exp,imp): command.add_argument('--max-row-bytes',type=int,default=DEFAULT_ROW_BYTES)
    args=parser.parse_args()
    if args.command is None: parser.error('a command is required')
    if not 1024<=args.max_row_bytes<=64*1024*1024: parser.error('max-row-bytes must be 1024 to 67108864')
    try:
        with Connection() as db:
            if args.command=='export': count=export_relation(db,args.relation,args.output,args.subset,filter(None,args.copy.split(',')),args.max_row_bytes)
            else: count=import_relation(db,args.target,args.input,loads(args.options),args.batch_rows,args.batch_bytes,args.max_row_bytes)
        print(dumps({'operation':args.command,'rows':count,'snapshot_only':True}))
    except (DatabaseError,ValueError,OSError) as error:
        print(str(error) if isinstance(error,DatabaseError) else 'Invalid file or options; operation aborted.',file=sys.stderr);return 1
    return 0

if __name__=='__main__': sys.exit(main())
