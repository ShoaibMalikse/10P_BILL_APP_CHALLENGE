"""Re-download the two submission CSVs of an existing run through ORDS.

Usage: python source/scripts/download_run.py <run_id> [output_dir]
The CSVs are rebuilt by BD_BATCH from stored data (no new LLM calls), e.g. after
re-answering a bill. Reads ORDS_* from .env; never prints the secret.
"""
import base64, json, os, sys, urllib.error, urllib.request

root = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..')
env = {}
for line in open(os.path.join(root, '.env'), encoding='utf-8'):
    if '=' in line and not line.lstrip().startswith('#'):
        k, v = line.split('=', 1)
        env[k.strip()] = v.strip().strip('"\'')
base = env['ORDS_BASE_URL'].rstrip('/')


def req(url, data=None, headers=None, method='GET'):
    r = urllib.request.Request(url, data=data, headers=headers or {}, method=method)
    try:
        with urllib.request.urlopen(r, timeout=300) as resp:
            return resp.status, resp.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()


basic = base64.b64encode(f"{env['ORDS_CLIENT_ID']}:{env['ORDS_CLIENT_SECRET']}".encode()).decode()
st, body = req(base + '/oauth/token', b'grant_type=client_credentials',
               {'Authorization': 'Basic ' + basic, 'Content-Type': 'application/x-www-form-urlencoded'}, 'POST')
if st != 200:
    sys.exit(f'token request failed: HTTP {st}')
auth = {'Authorization': 'Bearer ' + json.loads(body)['access_token']}

run_id = sys.argv[1]
out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(root, 'output')
os.makedirs(out, exist_ok=True)
for name in ('level1', 'level2'):
    st, body = req(f'{base}/bd/v1/runs/{run_id}/{name}.csv', headers=auth)
    if st != 200:
        sys.exit(f'{name}.csv: HTTP {st} {body[:300]!r}')
    path = os.path.join(out, f'{name}.csv')
    with open(path, 'wb') as f:          # bytes as served: no newline translation
        f.write(body)
    print(f'{path} ({len(body)} bytes)')
