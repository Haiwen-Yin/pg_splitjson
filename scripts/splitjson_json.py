#!/usr/bin/env python3
"""Exact JSON numbers for portable documents (no Python float round trip)."""
import json
from decimal import Decimal


def loads(raw):
    def invalid(_): raise ValueError('non-finite JSON number')
    return json.loads(raw, parse_float=Decimal, parse_constant=invalid)


def dumps(value, *, sort_keys=True):
    if value is None: return 'null'
    if value is True: return 'true'
    if value is False: return 'false'
    if isinstance(value, str): return json.dumps(value, ensure_ascii=False)
    if isinstance(value, (int, Decimal)):
        if isinstance(value, Decimal) and not value.is_finite(): raise ValueError('non-finite JSON number')
        return str(value)
    if isinstance(value, float): return json.dumps(value, allow_nan=False)
    if isinstance(value, (tuple, list)): return '['+','.join(dumps(v,sort_keys=sort_keys) for v in value)+']'
    if isinstance(value, dict):
        if any(not isinstance(k,str) for k in value): raise ValueError('JSON object key must be text')
        keys=sorted(value) if sort_keys else value
        return '{'+','.join(dumps(k)+':'+dumps(value[k],sort_keys=sort_keys) for k in keys)+'}'
    raise ValueError('unsupported JSON type')
