#!/usr/bin/env bash
# generate.sh - folder of bill images -> level1.csv + level2.csv through the ORDS API.
#
#   source/scripts/generate.sh <bills_dir> <level1_template.csv> <level2_template.csv> <output_dir>
#
# Settings (from .env in the repo root / current dir, or the environment):
#   ORDS_BASE_URL       e.g. http://localhost:81/ords/billclg
#   ORDS_CLIENT_ID      OAuth2 client id      (select client_id from user_ords_clients where name='bd_cli')
#   ORDS_CLIENT_SECRET  OAuth2 client secret  (see source/db/03_ords_module.sql)
#   ORDS_POLL_TIMEOUT   seconds to wait for the run (default 3600)
# Needs: bash, curl, python (3.8+, for JSON handling and the validator).
# Optional: ImageMagick (magick) to shrink images larger than 4.5 MB.
set -u

die()  { echo "ERROR: $*" >&2; exit 1; }
warn() { echo "WARN:  $*" >&2; }
info() { echo "$*"; }

[ $# -eq 4 ] || die "usage: $0 <bills_dir> <level1_template.csv> <level2_template.csv> <output_dir>"
BILLS_DIR=$1; T1=$2; T2=$3; OUT_DIR=$4
[ -d "$BILLS_DIR" ] || die "bills directory not found: $BILLS_DIR"
[ -f "$T1" ] || die "level1 template not found: $T1"
[ -f "$T2" ] || die "level2 template not found: $T2"

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_DIR=$(cd "$SCRIPT_DIR/../.." && pwd)

command -v curl >/dev/null 2>&1 || die "curl is required"
PY=""
for cand in python3 python py; do   # skip Windows Store stubs that exist but do not run
  if command -v "$cand" >/dev/null 2>&1 && "$cand" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' >/dev/null 2>&1; then PY=$cand; break; fi
done
[ -n "$PY" ] || die "python (3.8+) is required"

# ---- settings: environment wins, then .env
ENV_FILE=""
for f in "$REPO_DIR/.env" "./.env"; do [ -f "$f" ] && { ENV_FILE=$f; break; }; done
load_env() {
  local key=$1 val
  eval "val=\${$key:-}"
  if [ -z "$val" ] && [ -n "$ENV_FILE" ]; then
    val=$(grep -E "^[[:space:]]*(export[[:space:]]+)?$key=" "$ENV_FILE" | tail -n1 | sed -E "s/^[^=]*=//; s/\r$//; s/^[\"']//; s/[\"']$//")
  fi
  eval "$key=\$val"
}
load_env ORDS_BASE_URL; load_env ORDS_CLIENT_ID; load_env ORDS_CLIENT_SECRET; load_env ORDS_POLL_TIMEOUT
if [ -z "$ENV_FILE" ] && { [ -z "$ORDS_BASE_URL" ] || [ -z "$ORDS_CLIENT_ID" ] || [ -z "$ORDS_CLIENT_SECRET" ]; }; then
  die "no .env file found (looked in $REPO_DIR and the current directory) and ORDS_* are not set in the environment. Create .env with ORDS_BASE_URL, ORDS_CLIENT_ID, ORDS_CLIENT_SECRET (see source/db/03_ords_module.sql)."
fi
[ -n "$ORDS_BASE_URL" ]      || die "ORDS_BASE_URL is not set (.env or environment)"
[ -n "$ORDS_CLIENT_ID" ]     || die "ORDS_CLIENT_ID is not set (.env or environment)"
[ -n "$ORDS_CLIENT_SECRET" ] || die "ORDS_CLIENT_SECRET is not set (.env or environment)"
ORDS_BASE_URL=${ORDS_BASE_URL%/}
API="$ORDS_BASE_URL/bd/v1"
POLL_TIMEOUT=${ORDS_POLL_TIMEOUT:-3600}

WORK=$(mktemp -d 2>/dev/null || mktemp -d -t bdgen) || die "cannot create a temp dir"
trap 'rm -rf "$WORK"' EXIT
BODY="$WORK/body.out"
TOKEN=""
CODE=""

# Windows python needs native paths for files created by mktemp under Git Bash
pp() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }

jget() { # jget <file> <python-expr over d>
  "$PY" -I -c 'import sys,json
d=json.load(open(sys.argv[1],encoding="utf-8"))
print(eval(sys.argv[2]))' "$(pp "$1")" "$2" 2>/dev/null
}

get_token() {
  local rc
  CODE=$(printf 'user = "%s:%s"\n' "$ORDS_CLIENT_ID" "$ORDS_CLIENT_SECRET" |
    curl -sS -K - --connect-timeout 10 -o "$BODY" -w '%{http_code}' \
      -d grant_type=client_credentials "$ORDS_BASE_URL/oauth/token" 2>"$WORK/err")
  rc=$?
  if [ $rc -ne 0 ]; then
    die "cannot reach ORDS at $ORDS_BASE_URL (curl exit $rc: $(tr -d '\n' < "$WORK/err")). Is ORDS running and ORDS_BASE_URL correct?"
  fi
  case "$CODE" in
    200) TOKEN=$(jget "$BODY" 'd["access_token"]'); [ -n "$TOKEN" ] || die "token response had no access_token" ;;
    401) die "401 Unauthorized from the token endpoint: ORDS_CLIENT_ID / ORDS_CLIENT_SECRET are wrong (re-run source/db/03_ords_module.sql to set or rotate the secret)" ;;
    404) die "404 from $ORDS_BASE_URL/oauth/token: is the schema REST-enabled and ORDS_BASE_URL the schema base (e.g. http://localhost:81/ords/billclg)?" ;;
    *)   die "token request failed with HTTP $CODE: $(head -c 300 "$BODY")" ;;
  esac
}

# api <method> <path> [curl args...]  -> body in $BODY, status in $CODE. Refreshes the token once on 401.
api() {
  local method=$1 path=$2 rc attempt; shift 2
  for attempt in 1 2; do
    CODE=$(curl -sS --connect-timeout 10 -X "$method" -H "Authorization: Bearer $TOKEN" \
      -o "$BODY" -w '%{http_code}' "$@" "$API/$path" 2>"$WORK/err")
    rc=$?
    [ $rc -eq 0 ] || die "cannot reach ORDS at $API/$path (curl exit $rc: $(tr -d '\n' < "$WORK/err"))"
    if [ "$CODE" = "401" ] && [ $attempt -eq 1 ]; then get_token; continue; fi
    break
  done
}

api_err() { # human text of a failed call
  local m; m=$("$PY" -I -c 'import sys,json
try:
  d=json.load(open(sys.argv[1],encoding="utf-8")); print((d.get("error") or d.get("code") or "")+": "+(d.get("message") or ""))
except Exception:
  print(open(sys.argv[1],encoding="utf-8",errors="replace").read()[:200])' "$(pp "$BODY")" 2>/dev/null)
  echo "HTTP $CODE $m"
}

# ---- 1. token
info "[1/7] Getting an OAuth2 token from $ORDS_BASE_URL"
get_token
api GET health
case "$CODE" in
  200) : ;;
  *) warn "health check answered $(api_err) (continuing; the run will report the real problem)" ;;
esac

# ---- 2. run
info "[2/7] Creating a run"
api POST runs
[ "$CODE" = "201" ] || [ "$CODE" = "200" ] || die "create run failed: $(api_err)"
RUN_ID=$(jget "$BODY" 'd["run_id"]'); [ -n "$RUN_ID" ] || die "no run_id in response"
info "      run_id = $RUN_ID"

# ---- 3. templates
info "[3/7] Uploading the CSV templates"
"$PY" -I -c 'import sys,json
a=open(sys.argv[1],"rb").read().decode("utf-8-sig"); b=open(sys.argv[2],"rb").read().decode("utf-8-sig")
open(sys.argv[3],"w",encoding="utf-8",newline="").write(json.dumps({"level1_csv":a,"level2_csv":b}))' \
  "$T1" "$T2" "$(pp "$WORK/templates.json")" || die "cannot read the templates as UTF-8"
api POST "runs/$RUN_ID/templates" -H 'Content-Type: application/json; charset=utf-8' --data-binary "@$WORK/templates.json"
[ "$CODE" = "200" ] || die "template upload failed: $(api_err)"

# ---- 4. images
info "[4/7] Uploading bill images from $BILLS_DIR"
MAX_BYTES=$((4500 * 1024))
HAVE_MAGICK=0; command -v magick >/dev/null 2>&1 && HAVE_MAGICK=1
UP_OK=0; UP_FAIL=0; N=0
while IFS= read -r f; do
  N=$((N+1))
  name=$(basename "$f")
  size=$(wc -c < "$f" | tr -d ' ')
  send=$f
  if [ "$size" -gt "$MAX_BYTES" ]; then
    if [ $HAVE_MAGICK -eq 1 ]; then
      ext="${name##*.}"; small="$WORK/small.$ext"
      for dim in 3000x3000 2400x2400 1800x1800; do
        magick "$f" -auto-orient -resize "${dim}>" -strip -quality 88 "$small" 2>/dev/null || break
        [ "$(wc -c < "$small" | tr -d ' ')" -le "$MAX_BYTES" ] && break
      done
      if [ -f "$small" ] && [ "$(wc -c < "$small" | tr -d ' ')" -le "$MAX_BYTES" ]; then
        warn "$name is $((size/1024)) KB (> 4.5 MB): resized with ImageMagick to $(( $(wc -c < "$small" | tr -d ' ')/1024 )) KB"
        send=$small
      else
        warn "$name is $((size/1024)) KB (> 4.5 MB) and could not be shrunk below the limit; uploading the original"
      fi
    else
      warn "$name is $((size/1024)) KB (> 4.5 MB) and ImageMagick (magick) is not installed; uploading the original, the API may reject it"
    fi
  fi
  case "${name##*.}" in
    png|PNG) ct=image/png ;;
    *)       ct=image/jpeg ;;
  esac
  api POST "runs/$RUN_ID/bills" -H "X-File-Name: $name" -H "Content-Type: $ct" --data-binary "@$send"
  if [ "$CODE" = "201" ] || [ "$CODE" = "200" ]; then
    UP_OK=$((UP_OK+1)); info "      uploaded $name"
  else
    UP_FAIL=$((UP_FAIL+1)); warn "upload of $name failed: $(api_err)"
  fi
  rm -f "$WORK"/small.*
done < <(find "$BILLS_DIR" -maxdepth 1 -type f \( -iname '*.png' -o -iname '*.jpg' -o -iname '*.jpeg' \) | LC_ALL=C sort)
[ "$N" -gt 0 ]     || die "no .png / .jpg files in $BILLS_DIR"
[ "$UP_OK" -gt 0 ] || die "none of the $N images could be uploaded"

# ---- 5. start + poll
info "[5/7] Starting the run ($UP_OK bills)"
api POST "runs/$RUN_ID/start"
case "$CODE" in 200|202) : ;; *) die "start failed: $(api_err)" ;; esac

info "[6/7] Waiting for the run to finish (timeout ${POLL_TIMEOUT}s)"
START=$(date +%s); STATUS=""
while :; do
  api GET "runs/$RUN_ID"
  [ "$CODE" = "200" ] || die "status poll failed: $(api_err)"
  LINE=$("$PY" -I -c 'import sys,json
d=json.load(open(sys.argv[1],encoding="utf-8"))
print(d.get("status",""),d.get("done",0),d.get("total",0),d.get("errors",0))' "$(pp "$BODY")")
  set -- $LINE; STATUS=$1; DONE=${2:-0}; TOTAL=${3:-0}; ERRS=${4:-0}
  printf '      [%4ss] status=%s  bills %s/%s done, %s with errors\n' "$(( $(date +%s) - START ))" "$STATUS" "$DONE" "$TOTAL" "$ERRS"
  case "$STATUS" in DONE|ERROR|CANCELLED) break ;; esac
  [ $(( $(date +%s) - START )) -lt "$POLL_TIMEOUT" ] || die "timed out after ${POLL_TIMEOUT}s (run $RUN_ID is still $STATUS; re-download later with GET $API/runs/$RUN_ID/level1.csv)"
  sleep 5
done

# ---- 6. download
info "[7/7] Downloading the CSVs into $OUT_DIR"
mkdir -p "$OUT_DIR" || die "cannot create $OUT_DIR"
for n in level1 level2; do
  api GET "runs/$RUN_ID/$n.csv"
  [ "$CODE" = "200" ] || die "download of $n.csv failed: $(api_err)"
  cp "$BODY" "$OUT_DIR/$n.csv"
  info "      $OUT_DIR/$n.csv ($(wc -c < "$OUT_DIR/$n.csv" | tr -d ' ') bytes)"
done

# ---- validate + summary
echo
echo "== validate_csv.py"
"$PY" -I "$SCRIPT_DIR/validate_csv.py" "$OUT_DIR/level1.csv" "$OUT_DIR/level2.csv" "$T1" "$T2"
VRC=$?

echo
echo "== summary"
echo "run_id     : $RUN_ID"
echo "run status : $STATUS ($DONE/$TOTAL bills done, $ERRS with errors; $UP_FAIL upload failures)"
echo "level1.csv : $(( $(wc -l < "$OUT_DIR/level1.csv") )) lines    level2.csv : $(( $(wc -l < "$OUT_DIR/level2.csv") )) lines"
echo "validation : $([ $VRC -eq 0 ] && echo PASS || echo FAIL)"
[ $VRC -eq 0 ] && [ "$STATUS" = "DONE" ] && [ "$UP_FAIL" -eq 0 ] && exit 0
exit 1
