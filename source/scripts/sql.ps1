<#
  sql.ps1  -  run a SQLcl script (or inline commands) against the saved BILLCLG connection.

  Usage:
    ./source/scripts/sql.ps1 -File source/db/01_ddl.sql
    ./source/scripts/sql.ps1 -Cmd "apex validate -input source/apex -workspace BILLCLG"

  Env overrides:
    SQLCL_BIN   path to sql.exe   (default: C:\Oracle_SqlCl\sqlcl-new\sqlcl\bin\sql.exe, SQLcl 26.3.2;
                                   SQLcl 26.1 cannot import APEX 26.2 APEXlang)
    SQLCL_CONN  saved connection  (default: billclg; create once with
                                   conn -save billclg -savepwd BILLCLG@//localhost:1521/FREEPDB1)
    DB_USER, DB_PASSWORD, DB_CONNECT  used instead when SQLCL_CONN is not set
                                   (e.g. loaded from .env by install.ps1)
  Runs from the repository root, so relative paths in scripts resolve against it.
#>
param(
    [string]$File,
    [string]$Cmd
)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$bin  = if ($env:SQLCL_BIN)  { $env:SQLCL_BIN }  else { 'C:\Oracle_SqlCl\sqlcl-new\sqlcl\bin\sql.exe' }
$conn = if ($env:SQLCL_CONN) { $env:SQLCL_CONN } else { 'billclg' }

# JDK on this machine needs a short Unix-domain-socket temp dir, or SQLcl fails with
# "Unable to establish loopback connection".
$sock = Join-Path $env:USERPROFILE '.sqt'
New-Item -ItemType Directory -Force $sock | Out-Null
$env:JAVA_TOOL_OPTIONS = "-Djdk.net.unixdomain.tmpdir=$sock"

if (-not $File -and -not $Cmd) { throw 'Pass -File <script.sql> or -Cmd "<commands>"' }

$tmp = [System.IO.Path]::GetTempFileName()
try {
    if ($File) {
        $full = (Resolve-Path $File).Path
        $body = "@`"$full`""
    } else {
        $body = $Cmd
    }
    # ASCII/no-BOM file + cmd redirection: piping strings from PowerShell adds a BOM
    # that breaks the first command, and Git Bash stdin fails with "Incorrect function".
    # define off: an '&' in PL/SQL text (e.g. "Billing & Payment") otherwise prompts and
    # silently skips the compile ("Substitution cancelled"). Scripts that need &1 turn it on.
    # Connection: a SQLcl saved connection (SQLCL_CONN, default billclg) or, when
    # DB_USER + DB_PASSWORD + DB_CONNECT are set and SQLCL_CONN is not, a connect
    # line written only into this temp script (deleted below), never on a command line.
    $connectLine = ''
    $target = "-name $conn"
    if (-not $env:SQLCL_CONN -and $env:DB_USER -and $env:DB_PASSWORD -and $env:DB_CONNECT) {
        $connectLine = "connect $($env:DB_USER)/`"$($env:DB_PASSWORD)`"@$($env:DB_CONNECT)`n"
        $target = '/nolog'
    }
    [System.IO.File]::WriteAllText($tmp, "${connectLine}set sqlblanklines on`nset define off`n$body`nexit`n", (New-Object System.Text.UTF8Encoding $false))
    Push-Location $repo
    cmd /c "`"$bin`" -thin -S $target < `"$tmp`" 2>nul"
    $code = $LASTEXITCODE
    Pop-Location
    exit $code
} finally {
    Remove-Item $tmp -ErrorAction SilentlyContinue
}
