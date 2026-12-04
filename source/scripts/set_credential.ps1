<#
  set_credential.ps1 - create or refresh the APEX Web Credential BD_ANTHROPIC
  (HTTP header x-api-key) in workspace BILLCLG from ANTHROPIC_API_KEY in .env.

  The key is never printed or committed. It is written only to a temp script
  that is deleted right after SQLcl runs. Re-runnable.

  Usage:  ./source/scripts/set_credential.ps1 [-EnvFile .env]
#>
param([string]$EnvFile)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
if (-not $EnvFile) { $EnvFile = Join-Path $repo '.env' }
if (-not (Test-Path $EnvFile)) { throw "No .env at $EnvFile. Copy source/.env.example to .env and set ANTHROPIC_API_KEY." }

$key = $null; $ws = 'BILLCLG'
foreach ($line in Get-Content $EnvFile) {
    if ($line -match '^\s*ANTHROPIC_API_KEY\s*=\s*(.+?)\s*$') { $key = $Matches[1].Trim('"', "'") }
    if ($line -match '^\s*APEX_WORKSPACE\s*=\s*(.+?)\s*$')    { $ws  = $Matches[1].Trim('"', "'") }
}
if (-not $key -or $key -eq 'your-api-key-here') { throw 'ANTHROPIC_API_KEY is missing or still the placeholder in .env' }
if ($key -match "'") { throw 'ANTHROPIC_API_KEY contains a quote character' }

$sql = @"
set feedback off
set serveroutput on
declare
    c_static constant varchar2(30) := 'BD_ANTHROPIC';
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
        p_client_id            => 'x-api-key',
        p_client_secret        => '$key');
    commit;
    dbms_output.put_line('Web Credential ' || c_static || ' set in workspace $ws');
end;
/
"@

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
    $key = $null
}
