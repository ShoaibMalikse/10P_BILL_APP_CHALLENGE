<#
  install.ps1  -  one-command install of the Utility Bill Decoder into an Oracle
  AI Database 26ai schema with APEX 26.2 + ORDS. Re-runnable: every step is
  idempotent (create or replace, guarded DDL, merges, APEX import overwrites app).

  Usage (from the repository root, after copying source/.env.example to .env):
    ./source/scripts/install.ps1                 # full install
    ./source/scripts/install.ps1 -SkipAdmin      # schema user has no DBA rights; a DBA ran 00_admin_prereqs.sql
    ./source/scripts/install.ps1 -SkipApp        # database objects only
    ./source/scripts/install.ps1 -OrdsSecret <s> # set/rotate the ORDS client secret (else: kept, or generated once)

  Reads .env: SQLCL_BIN, SQLCL_CONN (saved connection) or DB_USER/DB_PASSWORD/DB_CONNECT,
  APEX_WORKSPACE, GEMINI_API_KEY and/or ANTHROPIC_API_KEY, MODEL_PROVIDER and the
  <PROVIDER>_EXTRACT/VERIFY/CHAT_MODEL names.
  Secrets are never printed; API keys end up only in APEX Web Credentials.

  Steps
    1  00_admin_prereqs.sql   network ACLs for the LLM APIs, CREATE JOB      (DBA)
    2  01_ddl.sql             tables, views, triggers
    3  02_packages            all specs, then all bodies, then compile_schema; 0 errors required
    4  03_ords_module.sql     REST module bd.v1 + OAuth2 client bd_cli
    5  04_seed_config.sql     BD_CONFIG defaults, provider models
    6  06_prompts.sql         versioned LLM prompts into BD_PROMPT
    7  07_default_templates   bundled CSV templates (for runs without uploaded templates)
    8  set_credential.ps1     APEX Web Credentials BD_GEMINI / BD_ANTHROPIC from .env
    9  apex import            application 102 from source/apex (APEXlang)
   10  smoke test             BD_TEST unit tests + one tiny LLM call (proves the key and network)
#>
param(
    [switch]$SkipAdmin,
    [switch]$SkipApp,
    [string]$OrdsSecret = ''
)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$sql  = Join-Path $PSScriptRoot 'sql.ps1'
Set-Location $repo

function Step([string]$n, [string]$text) { Write-Host ''; Write-Host "[$n] $text" -ForegroundColor Cyan }
function Fail([string]$msg) { Write-Host "INSTALL FAILED: $msg" -ForegroundColor Red; exit 1 }

# --- .env -> process environment (values never echoed)
$envFile = Join-Path $repo '.env'
if (-not (Test-Path $envFile)) { Fail "no .env in $repo. Copy source/.env.example to .env and fill it in." }
foreach ($line in Get-Content $envFile) {
    if ($line -match '^\s*([A-Z_][A-Z0-9_]*)\s*=\s*(.*?)\s*$' -and $Matches[2] -ne '') {
        $v = $Matches[2].Trim('"', "'")
        if ($v -notlike 'your-*') { Set-Item -Path "Env:$($Matches[1])" -Value $v }
    }
}
$ws = if ($env:APEX_WORKSPACE) { $env:APEX_WORKSPACE } else { 'BILLCLG' }
if (-not $env:SQLCL_BIN) { $env:SQLCL_BIN = 'C:\Oracle_SqlCl\sqlcl-new\sqlcl\bin\sql.exe' }
if (-not (Test-Path $env:SQLCL_BIN)) { Fail "SQLcl not found at $($env:SQLCL_BIN). Install SQLcl 26.3+ and set SQLCL_BIN in .env." }

function Run-SqlFile([string]$file) {
    $out = & $sql -File $file 2>&1 | Out-String
    $code = $LASTEXITCODE
    if ($code -ne 0 -or $out -match '(?m)^(ORA|PLS|SP2)-\d{5}' ) {
        Write-Host $out
        Fail "$file (SQLcl exit $code)"
    }
    return $out
}
function Run-SqlCmd([string]$cmd) {
    $out = & $sql -Cmd $cmd 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { Write-Host $out; Fail "SQLcl command failed (exit $LASTEXITCODE)" }
    return $out
}

# --- 0. connection check
Step 0 'Checking the database connection'
$who = Run-SqlCmd "set heading off feedback off`nselect 'CONNECTED AS ' || user || ' / APEX ' || (select version_no from apex_release) from dual;"
if ($who -notmatch 'CONNECTED AS (\S+) / APEX (\S+)') { Write-Host $who; Fail 'could not connect (check SQLCL_CONN or DB_USER/DB_PASSWORD/DB_CONNECT in .env)' }
Write-Host "      connected as $($Matches[1]), APEX $($Matches[2])"

# --- 1. DBA prerequisites
if ($SkipAdmin) {
    Step 1 'Skipping 00_admin_prereqs.sql (-SkipAdmin): a DBA must have run it'
} else {
    Step 1 'Network ACLs and CREATE JOB (00_admin_prereqs.sql)'
    $out = & $sql -File source/db/00_admin_prereqs.sql 2>&1 | Out-String
    if ($out -match 'ORA-\d{5}') {
        Write-Host $out
        Write-Host '      WARN: needs DBA rights. Ask a DBA to run source/db/00_admin_prereqs.sql, then re-run with -SkipAdmin.' -ForegroundColor Yellow
    } else { Write-Host '      ACLs granted' }
}

# --- 2. tables
Step 2 'Tables, views and triggers (01_ddl.sql)'
Run-SqlFile source/db/01_ddl.sql | Out-Null
Write-Host '      done'

# --- 3. packages: specs, bodies, recompile; zero errors
Step 3 'PL/SQL packages (02_packages)'
$pk = Join-Path $repo 'source/db/02_packages'
$runner = Join-Path ([IO.Path]::GetTempPath()) ('bd_pkgs_' + [guid]::NewGuid().ToString('N') + '.sql')
$lines = @()
$lines += Get-ChildItem $pk -Filter *.pks | Sort-Object Name | ForEach-Object { "@`"$($_.FullName)`"" }
$lines += Get-ChildItem $pk -Filter *.pkb | Sort-Object Name | ForEach-Object { "@`"$($_.FullName)`"" }
$lines += 'exec dbms_utility.compile_schema(user, false)'
[IO.File]::WriteAllText($runner, ($lines -join "`n") + "`n", (New-Object Text.UTF8Encoding $false))
try { & $sql -File $runner 2>&1 | Out-Null } finally { Remove-Item $runner -ErrorAction SilentlyContinue }
$err = Run-SqlCmd "set heading off feedback off`nselect 'ERRS=' || count(*) from user_errors where name like 'BD!_%' escape '!';`nselect name || ' ' || type || ' line ' || line || ': ' || substr(text,1,200) from user_errors where name like 'BD!_%' escape '!' order by name, line fetch first 20 rows only;"
if ($err -notmatch 'ERRS=0') { Write-Host $err; Fail 'packages compiled with errors (listed above)' }
Write-Host "      $((Get-ChildItem $pk -Filter *.pks).Count) packages compiled, 0 errors"

# --- 4. ORDS
Step 4 'ORDS REST module and OAuth2 client (03_ords_module.sql)'
$ordsOut = Run-SqlCmd "@source/db/03_ords_module.sql '$OrdsSecret'"
foreach ($l in ($ordsOut -split "`n")) {
    if ($l -match 'GENERATED client secret') { Write-Host "      $($l.Trim())" -ForegroundColor Yellow }   # shown once, by design
    elseif ($l -match 'ORDS_CLIENT_ID=\S+') { Write-Host "      $($Matches[0])  (put this in .env)" }
}

# --- 5..7 config, prompts, templates
Step 5 'Configuration defaults (04_seed_config.sql)'
Run-SqlFile source/db/04_seed_config.sql | Out-Null
Step 6 'LLM prompts (06_prompts.sql)'
Run-SqlFile source/db/06_prompts.sql | Out-Null
Step 7 'Bundled CSV templates (07_default_templates.sql)'
Run-SqlFile source/db/07_default_templates.sql | Out-Null
Write-Host '      done'

# --- 8. Web Credentials from .env
Step 8 'API keys into APEX Web Credentials (set_credential.ps1)'
# model names from .env override the seeded defaults; set_provider then copies the
# chosen provider's models into the active EXTRACT/VERIFY/CHAT_MODEL keys
$modelKeys = 'GEMINI_EXTRACT_MODEL','GEMINI_VERIFY_MODEL','GEMINI_CHAT_MODEL','ANTHROPIC_EXTRACT_MODEL','ANTHROPIC_VERIFY_MODEL','ANTHROPIC_CHAT_MODEL'
$cfg = @()
foreach ($k in $modelKeys) {
    $v = [Environment]::GetEnvironmentVariable($k)
    if ($v -and $v -match '^[A-Za-z0-9._:-]+$') { $cfg += "exec bd_core.set_config('$k', '$v')" }
}
$prov = if ($env:MODEL_PROVIDER) { $env:MODEL_PROVIDER } else { 'gemini' }
$cfg += "exec bd_llm.set_provider('$prov')"
Run-SqlCmd ($cfg -join "`n") | Out-Null
Write-Host "      provider: $prov ($($cfg.Count - 1) model name(s) from .env)"
& (Join-Path $PSScriptRoot 'set_credential.ps1') -EnvFile $envFile

# --- 9. APEX application
if ($SkipApp) {
    Step 9 'Skipping the APEX application (-SkipApp)'
} else {
    Step 9 "APEX application 102 into workspace $ws (apex import)"
    $imp = Run-SqlCmd "apex import -input source/apex -workspace $ws"
    if ($imp -notmatch 'Import successful') { Write-Host $imp; Fail 'apex import' }
    Write-Host '      Import successful'
}

# --- 10. smoke test
Step 10 'Smoke test'
$t = Run-SqlCmd "set serveroutput on size unlimited`nexec bd_test.run_all`nset heading off feedback off`nselect 'LLM PING ' || bd_llm.ping from dual;"
($t -split "`n") | Where-Object { $_ -match 'SUMMARY|LLM PING' } | ForEach-Object { Write-Host "      $($_.Trim())" }
if ($t -notmatch 'ALL GREEN') { Fail 'unit tests did not pass' }

$base = if ($env:ORDS_BASE_URL) { $env:ORDS_BASE_URL -replace '/[^/]+/?$', '' } else { 'http://localhost:8080/ords' }
Write-Host ''
Write-Host 'INSTALL OK' -ForegroundColor Green
Write-Host "  App:      $base/r/$($ws.ToLower())/utility-bill-decoder/home   (no login)"
Write-Host '  CSVs:     ./source/scripts/generate.ps1 data/test/bills data/test/csv/level1.csv data/test/csv/level2.csv output'
