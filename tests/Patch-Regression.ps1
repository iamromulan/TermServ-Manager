<#
    Patch regression test.

    Builds patchdiff (tools\PatchCheck) with each wrapper's Patch.cpp, then:
      0. Generated cases: Matcher-Tests.cpp builds code shapes for every register combination and
         checks what the register-independent patches make of them.
      1. Corpus: for every build in tests\corpus\manifest.json, downloads that termsrv.dll from
         Microsoft's symbol server, checks its SHA-256, and compares the regions patch() changes
         with the expected list. Any difference fails the test.
      2. Wrong DLL: a DLL without the strings must be left untouched, without a crash.
      3. This machine: runs against the local termsrv.dll, umrdp.dll and rdpendp.dll. A crash
         fails the test; "nothing patched" is only a warning, because a newer Windows build on
         the test machine is news, not a regression in the commit under test.

    Needs the normal x64 build first (zydis\msvc\bin\ReleaseX64). Nothing on the machine is changed.
    Run: powershell -ExecutionPolicy Bypass -File tests\Patch-Regression.ps1
#>
param(
    [string]$Repo = (Split-Path $PSScriptRoot -Parent),
    [string]$CacheDir = (Join-Path $env:TEMP 'termserv-corpus'),
    [switch]$BuildOnly   # only build patchdiff (used by tools\Compatibility)
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2
$failed = 0
function Fail([string]$m) { $script:failed++; Write-Host "  FAIL $m" -ForegroundColor Red }
function Pass([string]$m) { Write-Host "  ok   $m" }

# ---- compiler: use the one on PATH, or import a Visual Studio x64 environment
if (-not (Get-Command cl.exe -ErrorAction SilentlyContinue)) {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (-not (Test-Path $vswhere)) { throw 'cl.exe is not on PATH and vswhere.exe was not found. Install the Visual Studio C++ build tools.' }
    $vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if (-not $vs) { throw 'No Visual Studio installation with the C++ tools was found.' }
    $devcmd = Join-Path $vs 'Common7\Tools\VsDevCmd.bat'
    cmd /c "`"$devcmd`" -arch=x64 -host_arch=x64 >nul 2>nul && set" | ForEach-Object {
        if ($_ -match '^([^=]+)=(.*)$') { Set-Item -Path "env:$($Matches[1])" -Value $Matches[2] }
    }
}

# ---- build one patchdiff per wrapper
$out = Join-Path $Repo 'x64\PatchCheck'
New-Item -ItemType Directory -Force -Path $out | Out-Null
$zydisBin = Join-Path $Repo 'zydis\msvc\bin\ReleaseX64'
if (-not (Test-Path (Join-Path $zydisBin 'Zydis.lib'))) { throw "Build Zydis first (Release MD DLL, x64): $zydisBin\Zydis.lib is missing." }
Copy-Item (Join-Path $zydisBin 'Zydis.dll') $out -Force
$inc = @("/I$Repo\zydis\include", "/I$Repo\zydis\dependencies\zycore\include", "/I$Repo\zydis\msvc")
Write-Host 'Building patchdiff'
foreach ($w in 'TermWrap', 'UmWrap', 'EndpWrap') {
    $exe = Join-Path $out "patchdiff_$w.exe"
    # Only TermWrap has the per-patch report
    $defs = @('/DNDEBUG'); if ($w -eq 'TermWrap') { $defs += '/DHAS_REPORT' }
    $log = & cl.exe /nologo /O2 /MD /EHsc /std:c++17 @defs @inc (Join-Path $Repo 'tools\PatchCheck\patchdiff.cpp') (Join-Path $Repo "$w\Patch.cpp") "/Fo$out\" "/Fe$exe" /link (Join-Path $zydisBin 'Zydis.lib') advapi32.lib 2>&1
    if ($LASTEXITCODE -ne 0) { $log | Write-Host; throw "patchdiff for $w did not build." }
    Pass "patchdiff_$w.exe"
}

if ($BuildOnly) { exit 0 }

# ---- 0. generated cases for the register-independent patches
Write-Host "`nRegister-independent patches (generated cases)"
$mt = Join-Path $out 'matcher-tests.exe'
$log = & cl.exe /nologo /O2 /MD /EHsc /std:c++17 /DNDEBUG @inc (Join-Path $PSScriptRoot 'Matcher-Tests.cpp') "/Fo$out\" "/Fe$mt" /link (Join-Path $zydisBin 'Zydis.lib') advapi32.lib 2>&1
if ($LASTEXITCODE -ne 0) { $log | Write-Host; throw 'Matcher-Tests.cpp did not build.' }
$prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
$mtOut = @(& $mt 2>$null | ForEach-Object { "$_" })
$mtCode = $LASTEXITCODE
$ErrorActionPreference = $prev
if ($mtCode -eq 0) { Pass ($mtOut | Select-Object -Last 1) } else { $mtOut | ForEach-Object { Write-Host "       $_" }; Fail "generated cases: exit code $mtCode" }

function Invoke-PatchDiff([string]$Wrapper, [string]$Dll) {
    # Returns the exit code and the changed regions as "0xRVA:length"
    $exe = Join-Path $out "patchdiff_$Wrapper.exe"
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $lines = @(& $exe $Dll 2>&1 | ForEach-Object { "$_" })
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    $regions = @($lines | ForEach-Object { if ($_ -match 'RVA (0x[0-9A-F]+) len\s+(\d+)') { "$($Matches[1]):$($Matches[2])" } })
    # TermWrap's report: "report: <patch> <status> ..."; every patch that is not "applied" is listed
    $notApplied = @($lines | ForEach-Object { if ($_ -match 'report:\s+(\S+)\s+(.+?)\s*$' -and $Matches[2] -notmatch '^applied') { "$($Matches[1]) $($Matches[2])" } })
    $reported = @($lines | Where-Object { $_ -match 'report:' }).Count
    [pscustomobject]@{ ExitCode = $code; Regions = $regions; Lines = $lines; Reported = $reported; NotApplied = $notApplied }
}

# ---- 1. corpus
Write-Host "`nCorpus"
$manifest = Get-Content (Join-Path $PSScriptRoot 'corpus\manifest.json') -Raw | ConvertFrom-Json
foreach ($b in $manifest.builds) {
    $name = "$($b.file) $($b.version) ($($b.arch))"
    $dir = Join-Path $CacheDir $b.key
    $path = Join-Path $dir $b.file
    if (-not (Test-Path $path)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        $url = "https://msdl.microsoft.com/download/symbols/$($b.file)/$($b.key)/$($b.file)"
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        try { Invoke-WebRequest -Uri $url -OutFile $path -UseBasicParsing -TimeoutSec 120 }
        catch { Fail "$name could not be downloaded from $url ($($_.Exception.Message))"; continue }
    }
    $sha = (Get-FileHash $path -Algorithm SHA256).Hash
    if ($sha -ne $b.sha256) { Remove-Item $path -Force; Fail "$name has the wrong SHA-256 ($sha); the cached file was removed"; continue }
    $r = Invoke-PatchDiff $b.wrapper $path
    $expected = @($b.regions)
    if ($r.ExitCode -ne 0) { Fail "$name patchdiff exited with $($r.ExitCode)"; continue }
    if (($r.Regions -join ' ') -eq ($expected -join ' ') -and $r.Reported -eq 6 -and -not $r.NotApplied.Count) {
        Pass "$name $($r.Regions.Count) regions as expected, all 6 patches reported applied"
    } elseif (($r.Regions -join ' ') -eq ($expected -join ' ')) {
        Fail "$name regions are right, but the report says: $($r.Reported) patches reported; not applied: $($r.NotApplied -join '; ')"
    } else {
        Fail "$name patched regions changed"
        Write-Host "       expected: $($expected -join ' ')"
        Write-Host "       got     : $($r.Regions -join ' ')"
        $r.Lines | ForEach-Object { Write-Host "       $_" }
    }
}

# ---- 2. a DLL without the strings
Write-Host "`nWrong DLL (must be left untouched, without a crash)"
$wrong = Join-Path $env:SystemRoot 'System32\mstscax.dll'
foreach ($w in 'TermWrap', 'UmWrap', 'EndpWrap') {
    $r = Invoke-PatchDiff $w $wrong
    if ($w -eq 'TermWrap' -and $r.NotApplied.Count -ne 6) { Fail "TermWrap on mstscax.dll: the report should list 6 patches as not found, it lists $($r.NotApplied.Count)" }
    elseif ($r.ExitCode -eq 0 -and $r.Regions.Count -eq 0) { Pass "$w on mstscax.dll: nothing patched" }
    else { Fail "$w on mstscax.dll: exit $($r.ExitCode), $($r.Regions.Count) regions" }
}

# ---- 3. this machine's own files
Write-Host "`nThis machine"
foreach ($t in @(@('TermWrap', 'termsrv.dll'), @('UmWrap', 'umrdp.dll'), @('EndpWrap', 'rdpendp.dll'))) {
    $dll = Join-Path $env:SystemRoot "System32\$($t[1])"
    if (-not (Test-Path $dll)) { Write-Host "  skip $($t[1]) (not on this machine)"; continue }
    $ver = (Get-Item $dll).VersionInfo.FileVersionRaw
    $r = Invoke-PatchDiff $t[0] $dll
    if ($r.ExitCode -ne 0) { Fail "$($t[1]) $ver patchdiff exited with $($r.ExitCode)"; continue }
    if ($r.Regions.Count -eq 0) {
        Write-Host "::warning::$($t[0]) patched nothing in $($t[1]) $ver on this machine"
        $r.Lines | ForEach-Object { Write-Host "       $_" }
    } else {
        Pass "$($t[1]) $ver $($r.Regions.Count) regions: $($r.Regions -join ' ')"
    }
}

Write-Host ''
if ($failed) { Write-Host "$failed check(s) FAILED" -ForegroundColor Red; exit 1 }
Write-Host 'All checks passed'
exit 0
