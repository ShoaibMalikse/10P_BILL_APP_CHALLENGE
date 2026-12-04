"""Dev helper: upload one bill image via ORDS and process it synchronously.
Usage: python source/scripts/process_one.py data/train/bills/KESC_0008.png
Reads ORDS_* from .env; never prints the secret."""
import base64, json, os, sys, urllib.request

env = {}
for line in open(os.path.join(os.path.dirname(__file__), '..', '..', '.env'), encoding='utf-8'):
    if '=' in line and not line.lstrip().startswith('#'):
        k, v = line.split('=', 1)
        env[k.strip()] = v.strip().strip('"\'')
base = env['ORDS_BASE_URL'].rstrip('/')

def req(url, data=None, headers=None, method='POST'):
    r = urllib.request.Request(url, data=data, headers=headers or {}, method=method)
    try:
        with urllib.request.urlopen(r, timeout=900) as resp:
            return resp.status, resp.read().decode('utf-8')
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode('utf-8', 'replace')

basic = base64.b64encode(f"{env['ORDS_CLIENT_ID']}:{env['ORDS_CLIENT_SECRET']}".encode()).decode()
st, body = req(base + '/oauth/token', b'grant_type=client_credentials',
               {'Authorization': 'Basic ' + basic, 'Content-Type': 'application/x-www-form-urlencoded'})
assert st == 200, f'token HTTP {st}'
tok = json.loads(body)['access_token']
auth = {'Authorization': 'Bearer ' + tok}

path = sys.argv[1]
name = os.path.basename(path)
mime = 'image/png' if name.lower().endswith('.png') else 'image/jpeg'
st, body = req(base + '/bd/v1/bills', open(path, 'rb').read(),
               dict(auth, **{'Content-Type': mime, 'X-File-Name': name}))
print('create', st, body)
bill_id = json.loads(body)['bill_id']
st, body = req(f'{base}/bd/v1/bills/{bill_id}/process', b'', auth)
print('process', st)
print(json.dumps(json.loads(body), indent=1, ensure_ascii=False)[:6000])
