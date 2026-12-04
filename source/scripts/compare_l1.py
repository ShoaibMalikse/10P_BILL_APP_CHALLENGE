"""Compare stored l1_json for a bill_id with the training fixture. Usage: compare_l1.py <bill_id> <bill_code>"""
import json, subprocess, sys
bid, code = sys.argv[1], sys.argv[2]
out = subprocess.run(['powershell','-NoProfile','-File','source/scripts/sql.ps1','-Cmd',
    f"set long 100000 longchunksize 100000 pagesize 0 linesize 32767 heading off feedback off\nselect json_serialize(l1_json returning clob) from bd_bill where bill_id={bid};"],
    capture_output=True, text=True, encoding='utf-8').stdout
norm = lambda o: json.loads(json.dumps(o), parse_int=float)
got = norm(json.loads(out[out.index('{'):out.rindex('}')+1]))
exp = norm(json.load(open(f'source/tests/fixtures/{code}.json', encoding='utf-8'))['level1'])
ok = 0
for k in exp:
    g, e = got.get(k), exp[k]
    if isinstance(e, list):
        same = sorted(json.dumps(x, sort_keys=True) for x in (g or [])) == sorted(json.dumps(x, sort_keys=True) for x in e)
    else:
        same = g == e
    ok += same
    if not same: print(f'  DIFF {k}: got {json.dumps(g)} expected {json.dumps(e)}')
print(f'{code}: {ok}/{len(exp)} keys match; key order ok: {list(got.keys()) == list(exp.keys())}')
