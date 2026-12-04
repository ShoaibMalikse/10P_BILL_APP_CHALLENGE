<#
  load_prompts.ps1 - generate source/db/06_prompts.sql from source/prompts/*.md and *.json
  (README.md excluded), and optionally install it.

  Each file becomes one BD_PROMPT row (MERGE on name + version):
    name    = file name without extension and without a trailing _vN
              (extract_system_v1.md -> extract_system, record_bill.tool.json -> record_bill.tool)
    version = N from _vN, else 1
    body    = file text (UTF-8, CRLF normalised to LF)
    is_active = 'Y' only for the highest version of each name
    body_hash = SHA-256 (hex) of the UTF-8 body; bd_core.sha256(body) must match

  The generated script is pure ASCII and safe for any file content:
    * printable ASCII goes in to_clob(q'<d>...<d>') literals (< 32K each), with a
      delimiter <d> chosen so that "<d>'" never occurs in the text
    * every other character (Urdu, symbols, control chars) goes in
      to_clob(unistr('\XXXX...')) segments, so SQLcl's file encoding never matters
    * a line starting with # / . @ ! - starts a new literal, so it is never at the
      start of a physical line SQLcl could treat as a command or block terminator
    * set define off (no & substitution)

  Usage:
    ./source/scripts/load_prompts.ps1            # generate only
    ./source/scripts/load_prompts.ps1 -Install   # generate and run it via sql.ps1
#>
param([switch]$Install)
$ErrorActionPreference = 'Stop'
$repo    = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$srcDir  = Join-Path $repo 'source\prompts'
$outFile = Join-Path $repo 'source\db\06_prompts.sql'
$utf8    = New-Object System.Text.UTF8Encoding $false

$maxQ    = 6000     # chars per q-literal (ASCII only, so bytes = chars)
$maxU    = 1000     # UTF-16 code units per unistr() segment (5 chars each)
$delims  = @('~','^','|','!','#','@','%','*','+','=',':',';','?','$')

function Get-Sha256Hex([byte[]]$bytes) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return (($sha.ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') }) -join '') }
    finally { $sha.Dispose() }
}

function Format-QLiteral([string]$text) {
    foreach ($d in $delims) {
        if (-not $text.Contains($d + "'")) { return "to_clob(q'" + $d + $text + $d + "')" }
    }
    throw 'No safe q-quote delimiter for a chunk'
}

function Format-Unistr([string]$text) {
    $sb = New-Object System.Text.StringBuilder
    foreach ($ch in $text.ToCharArray()) { [void]$sb.Append('\').Append(([int]$ch).ToString('X4')) }
    return "to_clob(unistr('" + $sb.ToString() + "'))"
}

# split a body into SQL expression segments
function Get-Segments([string]$body) {
    $segs = New-Object System.Collections.Generic.List[string]
    $q = New-Object System.Text.StringBuilder
    $u = New-Object System.Text.StringBuilder
    $atLineStart = $true
    $flushQ = { if ($q.Length -gt 0) { $segs.Add((Format-QLiteral $q.ToString())); [void]$q.Clear() } }
    $flushU = { if ($u.Length -gt 0) { $segs.Add((Format-Unistr $u.ToString())); [void]$u.Clear() } }
    for ($i = 0; $i -lt $body.Length; $i++) {
        $c = $body[$i]
        $code = [int]$c
        $plain = ($code -ge 32 -and $code -le 126) -or $code -eq 9 -or $code -eq 10
        if ($atLineStart -and $plain) {
            # first non-blank char of this line
            $j = $i
            while ($j -lt $body.Length -and ($body[$j] -eq ' ' -or $body[$j] -eq "`t")) { $j++ }
            if ($j -lt $body.Length -and '#/.@!-'.IndexOf($body[$j]) -ge 0) { & $flushQ }
        }
        if ($plain) {
            & $flushU
            [void]$q.Append($c)
            if ($q.Length -ge $maxQ) { & $flushQ }
        } else {
            & $flushQ
            [void]$u.Append($c)
            if ($u.Length -ge $maxU) { & $flushU }
        }
        $atLineStart = ($code -eq 10)
    }
    & $flushQ; & $flushU
    if ($segs.Count -eq 0) { $segs.Add("to_clob(' ')") }
    return ,$segs
}

$files = Get-ChildItem -Path $srcDir -File |
         Where-Object { ($_.Extension -in '.md', '.json') -and $_.Name -ne 'README.md' } |
         Sort-Object Name
if (-not $files) { throw "No prompt files in $srcDir" }

$prompts = @()
foreach ($f in $files) {
    $stem = [System.IO.Path]::GetFileNameWithoutExtension($f.Name)
    if ($stem -match '^(?<n>.+)_v(?<v>\d+)$') { $name = $Matches['n']; $ver = [int]$Matches['v'] }
    else { $name = $stem; $ver = 1 }
    $body = [System.IO.File]::ReadAllText($f.FullName, $utf8)
    if ($body.Length -gt 0 -and [int]$body[0] -eq 0xFEFF) { $body = $body.Substring(1) }
    $body = $body.Replace("`r`n", "`n")
    $prompts += [pscustomobject]@{
        Name = $name; Version = $ver; File = $f.Name; Body = $body
        Hash = Get-Sha256Hex ($utf8.GetBytes($body))
    }
}

# latest version per name
$latest = @{}
foreach ($p in $prompts) {
    if (-not $latest.ContainsKey($p.Name) -or $latest[$p.Name] -lt $p.Version) { $latest[$p.Name] = $p.Version }
}

function Sql-Str([string]$s) { return "'" + $s.Replace("'", "''") + "'" }

$sb = New-Object System.Text.StringBuilder
[void]$sb.Append(@"
--------------------------------------------------------------------------------
-- 06_prompts.sql  --  GENERATED by source/scripts/load_prompts.ps1. Do not edit.
-- Loads source/prompts/*.md and *.json into BD_PROMPT (MERGE on name + version);
-- the highest version of each name is the active one. Re-runnable.
-- Usage: ./source/scripts/sql.ps1 -File source/db/06_prompts.sql
--------------------------------------------------------------------------------
whenever sqlerror exit failure rollback
set define off
set feedback off
set serveroutput on

declare
    l_body clob;

    procedure load(p_name in varchar2, p_version in number, p_file in varchar2,
                   p_hash in varchar2, p_body in clob)
    is
    begin
        merge into bd_prompt p
        using (select p_name as name, p_version as version from dual) s
           on (p.name = s.name and p.version = s.version)
         when matched then update
              set p.body = p_body, p.file_name = p_file, p.body_hash = p_hash,
                  p.description = 'source/prompts/' || p_file, p.is_active = 'N'
         when not matched then insert (name, version, body, is_active, file_name, body_hash, description)
              values (p_name, p_version, p_body, 'N', p_file, p_hash, 'source/prompts/' || p_file);
        dbms_output.put_line('  ' || p_name || ' v' || p_version || ' (' || dbms_lob.getlength(p_body) || ' chars)');
    end load;
begin

"@)

foreach ($p in $prompts) {
    $segs = Get-Segments $p.Body
    [void]$sb.Append("    -- $($p.File)`n    l_body := ")
    for ($k = 0; $k -lt $segs.Count; $k++) {
        if ($k -gt 0) { [void]$sb.Append("`n        || ") }
        [void]$sb.Append($segs[$k])
    }
    [void]$sb.Append(";`n")
    [void]$sb.Append("    load($(Sql-Str $p.Name), $($p.Version), $(Sql-Str $p.File), $(Sql-Str $p.Hash), l_body);`n`n")
}

$names = ($latest.Keys | Sort-Object | ForEach-Object { Sql-Str $_ }) -join ', '
[void]$sb.Append("    -- activate the latest version of each name`n")
[void]$sb.Append("    update bd_prompt set is_active = 'N' where name in ($names) and is_active = 'Y';`n")
foreach ($n in ($latest.Keys | Sort-Object)) {
    [void]$sb.Append("    update bd_prompt set is_active = 'Y' where name = $(Sql-Str $n) and version = $($latest[$n]);`n")
}
[void]$sb.Append(@"
    commit;
end;
/

set feedback on
select name, version, is_active, dbms_lob.getlength(body) as chars,
       case when body_hash = bd_core.sha256(body) then 'OK' else 'MISMATCH' end as hash_check
  from bd_prompt
 order by name, version;

"@)

[System.IO.File]::WriteAllText($outFile, $sb.ToString().Replace("`r`n", "`n"), (New-Object System.Text.ASCIIEncoding))
Write-Host "Generated $outFile ($($prompts.Count) prompts)"
foreach ($p in $prompts) { Write-Host ("  {0} v{1}  {2} chars  {3}" -f $p.Name, $p.Version, $p.Body.Length, $p.File) }

if ($Install) {
    & (Join-Path $PSScriptRoot 'sql.ps1') -File $outFile
    exit $LASTEXITCODE
}
