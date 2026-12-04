<#
  set_credential.ps1 - create or refresh the APEX Web Credentials for the LLM
  providers in workspace BILLCLG from .env:
      ANTHROPIC_API_KEY -> BD_ANTHROPIC  (HTTP header x-api-key)
      GEMINI_API_KEY    -> BD_GEMINI     (HTTP header x-goog-api-key)
  A provider whose key is missing or still a placeholder is skipped.

  Keys are never printed or committed. They are written only to a temp script
  that is deleted right after SQLcl runs. Re-runnable.

  Usage:  ./source/scripts/set_credential.ps1 [-EnvFile .env]
#>
param([string]$EnvFile)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
if (-not $EnvFile) { $EnvFile = Join-Path $repo '.env' }
if (-not (Test-Path $EnvFile)) { throw "No .env at $EnvFile. Copy source/.env.example to .env and set GEMINI_API_KEY and/or ANTHROPIC_API_KEY." }

$providers = @(
    @{ Var = 'ANTHROPIC_API_KEY'; Static = 'BD_ANTHROPIC'; Header = 'x-api-key' },
    @{ Var = 'GEMINI_API_KEY';    Static = 'BD_GEMINI';    Header = 'x-goog-api-key' }
)
$vals = @{}; $ws = 'BILLCLG'
foreach ($line in Get-Content $EnvFile) {
    if ($line -match '^\s*([A-Z_]+)\s*=\s*(.*?)\s*$') { $vals[$Matches[1]] = $Matches[2].Trim('"', "'") }
}
if ($vals['APEX_WORKSPACE']) { $ws = $vals['APEX_WORKSPACE'] }

$blocks = @()
foreach ($p in $providers) {
    $key = $vals[$p.Var]
    if (-not $key -or $key -like 'your-*') { Write-Host "skip $($p.Static): $($p.Var) not set"; continue }
    if ($key -match "'") { throw "$($p.Var) contains a quote character" }
    $blocks += @"
declare
    c_static constant varchar2(30) := '$($p.Static)';
    l_exists number;
begin
    apex_util.set_security_group_id(apex_util.find_security_group_id(p_workspace => '$ws'));
    select count(*) into l_exists
      from apex_workspace_credentials
     where workspace = '$ws' and static_id = c_static;
    if l_exists = 0 then
        apex_credential.create_credential(
            p_credential_name      => c_static,
            p_credential_static_id => c_static,
            p_authentication_type  => apex_credential.c_type_http_header,
            p_prompt_on_install    => false);
    end if;
    apex_credential.set_persistent_credentials(
        p_credential_static_id => c_static,
        p_client_id            => '$($p.Header)',
        p_client_secret        => '$key');
    commit;
    dbms_output.put_line('Web Credential ' || c_static || ' set in workspace $ws');
end;
/
"@
}
if ($blocks.Count -eq 0) { throw 'No API key found in .env (GEMINI_API_KEY or ANTHROPIC_API_KEY)' }
$sql = "set feedback off`nset serveroutput on`n" + ($blocks -join "`n")

$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("bdcred_" + [guid]::NewGuid().ToString('N') + '.sql')
try {
    [System.IO.File]::WriteAllText($tmp, $sql, (New-Object System.Text.UTF8Encoding $false))
    $sqlBin = if ($env:SQLCL_BIN) { $env:SQLCL_BIN } else { 'C:\Oracle_SqlCl\sqlcl-new\sqlcl\bin\sql.exe' }
    $conn   = if ($env:SQLCL_CONN) { $env:SQLCL_CONN } else { 'billclg' }
    $sock = Join-Path $env:USERPROFILE '.sqt'; New-Item -ItemType Directory -Force $sock | Out-Null
    $env:JAVA_TOOL_OPTIONS = "-Djdk.net.unixdomain.tmpdir=$sock"
    $runner = $tmp + '.run'
    [System.IO.File]::WriteAllText($runner, "@`"$tmp`"`nexit`n", (New-Object System.Text.UTF8Encoding $false))
    cmd /c "`"$sqlBin`" -thin -S -name $conn < `"$runner`" 2>nul"
} finally {
    Remove-Item $tmp, ($tmp + '.run') -ErrorAction SilentlyContinue
    $vals = $null; $sql = $null; $blocks = $null
}
