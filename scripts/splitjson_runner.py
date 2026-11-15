#!/usr/bin/env python3
"""Backend-bound task leases and bounded source transaction spill."""
import functools
import tempfile


class RunnerLease:
    def __init__(self,db,task,seconds=300): self.db=db; self.task=task; self.seconds=seconds; self.token=None; self.nested=False
    def __enter__(self):
        active=getattr(self.db,'_runner_active',{})
        if self.task in active:
            self.nested=True;self.token=active[self.task];self.check();return self
        self.token=self.db.execute('SELECT splitjson._runner_claim($1,$2::integer) token',[self.task,self.seconds])[0]['token']
        active[self.task]=self.token;self.db._runner_active=active;return self
    def check(self):
        self.db.execute('SELECT splitjson._runner_check($1,$2,$3::integer)',[self.task,self.token,self.seconds])
    def ack(self,slot,position):
        self.db.execute('SELECT splitjson._runner_ack($1,$2,$3::name,$4::pg_lsn,$5::integer)',[self.task,self.token,slot,position,self.seconds])
    def __exit__(self,*_):
        if self.nested: return
        if self.token:
            self.db._runner_active.pop(self.task,None)
            # Callers first roll back any failed transaction. A broken backend
            # releases its advisory lock automatically on disconnect.
            try: self.db.execute('SELECT splitjson._runner_release($1,$2)',[self.task,self.token])
            except Exception:
                if not _ or _[0] is None: raise
            self.token=None


def migration_owned(function):
    @functools.wraps(function)
    def owned(self,*args,**kwargs):
        if getattr(self,'lease',None): return function(self,*args,**kwargs)
        with RunnerLease(self.db,'migration:'+str(self.job),getattr(self,'lease_seconds',300)) as lease:
            self.lease=lease
            try: return function(self,*args,**kwargs)
            finally: self.lease=None
    return owned


class TransactionSpool:
    def __init__(self,memory_bytes=1024*1024,limit_bytes=1024*1024*1024,directory=None):
        if not 1024<=memory_bytes<=64*1024*1024 or not memory_bytes<=limit_bytes<=16*1024*1024*1024: raise ValueError('invalid WAL spool limits')
        self.file=tempfile.SpooledTemporaryFile(max_size=memory_bytes,mode='w+b',dir=directory,prefix='pg_splitjson-tx.')
        self.limit=limit_bytes; self.size=0; self.count=0;self.spilled=False
    def append(self,raw):
        data=(raw+'\n').encode();self.size+=len(data)
        if self.size>self.limit: raise ValueError('source transaction exceeds spill byte limit')
        self.file.write(data);self.count+=1;self.spilled=bool(getattr(self.file,'_rolled',False))
    def __iter__(self):
        self.file.seek(0)
        for line in self.file: yield line.decode()
    def close(self): self.file.close()
