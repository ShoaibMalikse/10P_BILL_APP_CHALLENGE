<#
  generate.ps1  -  folder of bill images -> level1.csv + level2.csv through the ORDS API.

  Usage:
    ./source/scripts/generate.ps1 <bills_dir> <level1_template.csv> <level2_template.csv> <output_dir>

  Settings (from .env in the repo root / current dir, or the environment):
    ORDS_BASE_URL       e.g. http://localhost:81/ords/billclg
    ORDS_CLIENT_ID      OAuth2 client id      (select client_id from user_ords_clients where name='bd_cli')
    ORDS_CLIENT_SECRET  OAuth2 client secret  (see source/db/03_ords_module.sql)
    ORDS_POLL_TIMEOUT   seconds to wait for the run (default 3600)
  Needs: Windows PowerShell 5.1+, curl.exe (ships with Windows 10+), python (3.8+, validator).
  Optional: ImageMagick (magick) to shrink images larger than 4.5 MB.
#>
param(
    [Parameter(Mandatory = $true, Position = 0)][string]$BillsDir,
    [Parameter(Mandatory = $true, Position = 1)][string]$Level1Template,
    [Parameter(Mandatory = $true, Position = 2)][string]$Level2Template,
    [Parameter(Mandatory = $true, Position = 3)][string]$OutputDir
)
$ErrorActionPreference = 'Stop'

function Fail([string]$msg) { Write-Host "ERROR: $msg" -ForegroundColor Red; exit 1 }
function Warn([string]$msg) { Write-Host "WARN:  $msg" -ForegroundColor Yellow }

if (-not (Test-Path -LiteralPath $BillsDir -PathType Container)) { Fail "bills directory not found: $BillsDir" }
if (-not (Test-Path -LiteralPath $Level1Template -PathType Leaf)) { Fail "level1 template not found: $Level1Template" }
if (-not (Test-Path -LiteralPath $Level2Template -PathType Leaf)) { Fail "level2 template not found: $Level2Template" }

$ScriptDir = $PSScriptRoot
$RepoDir   = (Resolve-Path (Join-Path $ScriptDir '..\..')).Path

$curl = Get-Command curl.exe -ErrorAction SilentlyContinue
if (-not $curl) { Fail 'curl.exe is required (Windows 10+ ships it in System32)' }
$py = $null
foreach ($cand in 'python', 'python3', 'py') {
    $cmd = Get-Command $cand -ErrorAction SilentlyContinue
    if ($cmd) {
        & $cmd.Source -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' 2>$null
        if ($LASTEXITCODE -eq 0) { $py = $cmd; break }
    }
}
if (-not $py) { Fail 'python (3.8+) is required for the validator' }

# ---- settings: environment wins, then .env
$envFile = $null
foreach ($c in @((Join-Path $RepoDir '.env'), (Join-Path (Get-Location).Path '.env'))) {
    if (Test-Path -LiteralPath $c -PathType Leaf) { $envFile = $c; break }
}
$dot = @{}
if ($envFile) {
    foreach ($line in [IO.File]::ReadAllLines($envFile)) {
        if ($line -match '^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$') {
            $v = $Matches[2]
            if ($v.Length -ge 2 -and (($v[0] -eq '"' -and $v[-1] -eq '"') -or ($v[0] -eq "'" -and $v[-1] -eq "'"))) { $v = $v.Substring(1, $v.Length - 2) }
            $dot[$Matches[1]] = $v
        }
    }
}
function Get-Setting([string]$name) {
    $v = [Environment]::GetEnvironmentVariable($name)
    if ([string]::IsNullOrEmpty($v) -and $dot.ContainsKey($name)) { $v = $dot[$name] }
    return $v
}
$BaseUrl = Get-Setting 'ORDS_BASE_URL'
$ClientId = Get-Setting 'ORDS_CLIENT_ID'
$ClientSecret = Get-Setting 'ORDS_CLIENT_SECRET'
$PollTimeout = Get-Setting 'ORDS_POLL_TIMEOUT'
if (-not $envFile -and (-not $BaseUrl -or -not $ClientId -or -not $ClientSecret)) {
    Fail "no .env file found (looked in $RepoDir and the current directory) and ORDS_* are not set in the environment. Create .env with ORDS_BASE_URL, ORDS_CLIENT_ID, ORDS_CLIENT_SECRET (see source/db/03_ords_module.sql)."
}
if (-not $BaseUrl)      { Fail 'ORDS_BASE_URL is not set (.env or environment)' }
if (-not $ClientId)     { Fail 'ORDS_CLIENT_ID is not set (.env or environment)' }
if (-not $ClientSecret) { Fail 'ORDS_CLIENT_SECRET is not set (.env or environment)' }
$BaseUrl = $BaseUrl.TrimEnd('/')
$Api = "$BaseUrl/bd/v1"
$TimeoutSec = 3600
if ($PollTimeout -match '^\d+$') { $TimeoutSec = [int]$PollTimeout }

$Work = Join-Path ([IO.Path]::GetTempPath()) ('bdgen_' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $Work | Out-Null
$BodyFile = Join-Path $Work 'body.out'
$script:Token = ''
$script:Code = 0

function Invoke-Curl([string[]]$CurlArgs, [string]$Config) {
    # returns the exit code; HTTP status -> $script:Code, body -> $BodyFile
    $all = @('-sS', '--connect-timeout', '10', '-o', $BodyFile, '-w', '%{http_code}') + $CurlArgs
    $ErrorActionPreference = 'Continue'   # native stderr must not become a terminating error
    # Secrets go in a curl config file (never on the command line). Written without a BOM:
    # piping a string from Windows PowerShell prepends one, which curl rejects.
    $cfgFile = $null
    if ($Config) {
        $cfgFile = Join-Path $Work ('cfg_' + [guid]::NewGuid().ToString('N'))
        [IO.File]::WriteAllText($cfgFile, $Config, (New-Object Text.UTF8Encoding $false))
        $all = @('-K', $cfgFile) + $all
    }
    try     { $out = & curl.exe @all 2>&1 }
    finally { if ($cfgFile) { Remove-Item $cfgFile -Force -ErrorAction SilentlyContinue } }
    $rc = $LASTEXITCODE
    $txt = ($out | ForEach-Object { "$_" }) -join ''
    if ($rc -eq 0 -and $txt -match '(\d{3})$') { $script:Code = [int]$Matches[1] } else { $script:Code = 0 }
    $script:CurlErr = $txt
    return $rc
}

function Read-Body { if (Test-Path $BodyFile) { return [IO.File]::ReadAllText($BodyFile, [Text.Encoding]::UTF8) } else { return '' } }

function Get-Token {
    $cfg = 'user = "{0}:{1}"' -f $ClientId, $ClientSecret
    $rc = Invoke-Curl @('-d', 'grant_type=client_credentials', "$BaseUrl/oauth/token") $cfg
    if ($rc -ne 0) { Fail "cannot reach ORDS at $BaseUrl (curl exit $rc : $($script:CurlErr)). Is ORDS running and ORDS_BASE_URL correct?" }
    switch ($script:Code) {
        200 { $script:Token = (Read-Body | ConvertFrom-Json).access_token; if (-not $script:Token) { Fail 'token response had no access_token' } }
        401 { Fail '401 Unauthorized from the token endpoint: ORDS_CLIENT_ID / ORDS_CLIENT_SECRET are wrong (re-run source/db/03_ords_module.sql to set or rotate the secret)' }
        404 { Fail "404 from $BaseUrl/oauth/token: is the schema REST-enabled and ORDS_BASE_URL the schema base (e.g. http://localhost:81/ords/billclg)?" }
        default { $b = Read-Body; Fail "token request failed with HTTP $($script:Code): $($b.Substring(0, [Math]::Min(300, $b.Length)))" }
    }
}

function Invoke-Api([string]$Method, [string]$Path, [string[]]$Extra = @()) {
    for ($attempt = 1; $attempt -le 2; $attempt++) {
        $a = @('-X', $Method, '-H', "Authorization: Bearer $($script:Token)") + $Extra + @("$Api/$Path")
        $rc = Invoke-Curl $a ''
        if ($rc -ne 0) { Fail "cannot reach ORDS at $Api/$Path (curl exit $rc : $($script:CurlErr))" }
        if ($script:Code -eq 401 -and $attempt -eq 1) { Get-Token; continue }
        break
    }
}

function Get-ApiError {
    $b = Read-Body
    try { $j = $b | ConvertFrom-Json; return "HTTP $($script:Code) $($j.error)$($j.code): $($j.message)" }
    catch { return "HTTP $($script:Code) $($b.Substring(0, [Math]::Min(200, $b.Length)))" }
}

try {
    # ---- 1. token
    Write-Host "[1/7] Getting an OAuth2 token from $BaseUrl"
    Get-Token
    Invoke-Api 'GET' 'health'
    if ($script:Code -ne 200) { Warn "health check answered $(Get-ApiError) (continuing; the run will report the real problem)" }

    # ---- 2. run
    Write-Host '[2/7] Creating a run'
    Invoke-Api 'POST' 'runs'
    if ($script:Code -ne 201 -and $script:Code -ne 200) { Fail "create run failed: $(Get-ApiError)" }
    $runId = (Read-Body | ConvertFrom-Json).run_id
    if (-not $runId) { Fail 'no run_id in response' }
    Write-Host "      run_id = $runId"

    # ---- 3. templates (read as UTF-8, sent unchanged inside a JSON string)
    Write-Host '[3/7] Uploading the CSV templates'
    $utf8 = New-Object Text.UTF8Encoding($false)
    $t1 = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $Level1Template).Path, $utf8).TrimStart([char]0xFEFF)
    $t2 = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $Level2Template).Path, $utf8).TrimStart([char]0xFEFF)
    $json = (@{ level1_csv = $t1; level2_csv = $t2 } | ConvertTo-Json -Compress)
    $tplFile = Join-Path $Work 'templates.json'
    [IO.File]::WriteAllText($tplFile, $json, $utf8)
    Invoke-Api 'POST' "runs/$runId/templates" @('-H', 'Content-Type: application/json; charset=utf-8', '--data-binary', "@$tplFile")
    if ($script:Code -ne 200) { Fail "template upload failed: $(Get-ApiError)" }

    # ---- 4. images
    Write-Host "[4/7] Uploading bill images from $BillsDir"
    $maxBytes = 4500 * 1024
    $magick = Get-Command magick -ErrorAction SilentlyContinue
    $images = @(Get-ChildItem -LiteralPath $BillsDir -File | Where-Object { $_.Extension -match '^\.(png|jpe?g)$' } | Sort-Object Name)
    if ($images.Count -eq 0) { Fail "no .png / .jpg files in $BillsDir" }
    $upOk = 0; $upFail = 0
    foreach ($img in $images) {
        $send = $img.FullName
        if ($img.Length -gt $maxBytes) {
            $kb = [int]($img.Length / 1024)
            if ($magick) {
                $small = Join-Path $Work ('small' + $img.Extension)
                foreach ($dim in '3000x3000', '2400x2400', '1800x1800') {
                    & magick $img.FullName -auto-orient -resize "$dim>" -strip -quality 88 $small 2>$null
                    if ($LASTEXITCODE -ne 0) { break }
                    if ((Get-Item $small).Length -le $maxBytes) { break }
                }
                if ((Test-Path $small) -and (Get-Item $small).Length -le $maxBytes) {
                    Warn "$($img.Name) is $kb KB (> 4.5 MB): resized with ImageMagick to $([int]((Get-Item $small).Length / 1024)) KB"
                    $send = $small
                } else { Warn "$($img.Name) is $kb KB (> 4.5 MB) and could not be shrunk below the limit; uploading the original" }
            } else { Warn "$($img.Name) is $kb KB (> 4.5 MB) and ImageMagick (magick) is not installed; uploading the original, the API may reject it" }
        }
        $ct = if ($img.Extension -ieq '.png') { 'image/png' } else { 'image/jpeg' }
        Invoke-Api 'POST' "runs/$runId/bills" @('-H', "X-File-Name: $($img.Name)", '-H', "Content-Type: $ct", '--data-binary', "@$send")
        if ($script:Code -eq 201 -or $script:Code -eq 200) { $upOk++; Write-Host "      uploaded $($img.Name)" }
        else { $upFail++; Warn "upload of $($img.Name) failed: $(Get-ApiError)" }
        Remove-Item (Join-Path $Work 'small.*') -ErrorAction SilentlyContinue
    }
    if ($upOk -eq 0) { Fail "none of the $($images.Count) images could be uploaded" }

    # ---- 5. start + poll
    Write-Host "[5/7] Starting the run ($upOk bills)"
    Invoke-Api 'POST' "runs/$runId/start"
    if ($script:Code -ne 200 -and $script:Code -ne 202) { Fail "start failed: $(Get-ApiError)" }

    Write-Host "[6/7] Waiting for the run to finish (timeout ${TimeoutSec}s)"
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        Invoke-Api 'GET' "runs/$runId"
        if ($script:Code -ne 200) { Fail "status poll failed: $(Get-ApiError)" }
        $st = Read-Body | ConvertFrom-Json
        Write-Host ('      [{0,4}s] status={1}  bills {2}/{3} done, {4} with errors' -f [int]$sw.Elapsed.TotalSeconds, $st.status, $st.done, $st.total, $st.errors)
        if ($st.status -in 'DONE', 'ERROR', 'CANCELLED') { break }
        if ($sw.Elapsed.TotalSeconds -ge $TimeoutSec) { Fail "timed out after ${TimeoutSec}s (run $runId is still $($st.status); re-download later with GET $Api/runs/$runId/level1.csv)" }
        Start-Sleep -Seconds 5
    }

    # ---- 6. download
    Write-Host "[7/7] Downloading the CSVs into $OutputDir"
    New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
    $outAbs = (Resolve-Path -LiteralPath $OutputDir).Path
    foreach ($n in 'level1', 'level2') {
        Invoke-Api 'GET' "runs/$runId/$n.csv"
        if ($script:Code -ne 200) { Fail "download of $n.csv failed: $(Get-ApiError)" }
        Copy-Item -LiteralPath $BodyFile -Destination (Join-Path $outAbs "$n.csv") -Force
        Write-Host "      $(Join-Path $outAbs "$n.csv") ($((Get-Item (Join-Path $outAbs "$n.csv")).Length) bytes)"
    }

    # ---- validate + summary
    Write-Host ''
    Write-Host '== validate_csv.py'
    & $py.Source -I (Join-Path $ScriptDir 'validate_csv.py') (Join-Path $outAbs 'level1.csv') (Join-Path $outAbs 'level2.csv') $Level1Template $Level2Template
    $vrc = $LASTEXITCODE

    Write-Host ''
    Write-Host '== summary'
    Write-Host "run_id     : $runId"
    Write-Host "run status : $($st.status) ($($st.done)/$($st.total) bills done, $($st.errors) with errors; $upFail upload failures)"
    $l1 = @(Get-Content -LiteralPath (Join-Path $outAbs 'level1.csv')).Count
    $l2 = @(Get-Content -LiteralPath (Join-Path $outAbs 'level2.csv')).Count
    Write-Host "level1.csv : $l1 lines    level2.csv : $l2 lines"
    Write-Host ("validation : " + $(if ($vrc -eq 0) { 'PASS' } else { 'FAIL' }))
    if ($vrc -eq 0 -and $st.status -eq 'DONE' -and $upFail -eq 0) { $exitCode = 0 } else { $exitCode = 1 }
}
finally {
    Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
}
exit $exitCode
