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
    [switch]$BuildOnly,  # only build patchdiff (used by tools\Compatibility)
    [switch]$LogEvents   # also have UmWrap write its event log entry and read it back (CI only:
                         # it adds an entry to this machine's Application log)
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
    $defs = @('/DNDEBUG'); if ($w -eq 'TermWrap') { $defs += '/DHAS_REPORT' } else { $defs += '/DHAS_WRAP_REPORT' }
    $log = & cl.exe /nologo /O2 /MD /EHsc /std:c++17 @defs @inc (Join-Path $Repo 'tools\PatchCheck\patchdiff.cpp') (Join-Path $Repo "$w\Patch.cpp") "/Fo$out\" "/Fe$exe" /link (Join-Path $zydisBin 'Zydis.lib') advapi32.lib 2>&1
    if ($LASTEXITCODE -ne 0) { $log | Write-Host; throw "patchdiff for $w did not build." }
    Pass "patchdiff_$w.exe"
}

# The ARM64 searches read ARM64 instructions but are plain C++, so they also run as x64 code.
# Windows will not load an ARM64 dll here, so this build of patchdiff lays the file's sections
# out by hand (/DMAP_BY_HAND). It lets the ARM64 builds in the corpus be checked on any x64
# machine; tests\Arm64-Check.ps1 runs the same files natively on an ARM64 machine.
foreach ($w in 'TermWrap', 'UmWrap', 'EndpWrap') {
    $exe = Join-Path $out "patchdiff_${w}ARM64.exe"
    $defs = @('/DNDEBUG', '/DMAP_BY_HAND'); if ($w -eq 'TermWrap') { $defs += '/DHAS_REPORT' } else { $defs += '/DHAS_WRAP_REPORT' }
    $log = & cl.exe /nologo /O2 /MD /EHsc /std:c++17 @defs @inc (Join-Path $Repo 'tools\PatchCheck\patchdiff.cpp') (Join-Path $Repo "${w}ARM64\PatchARM64.cpp") "/Fo$out\" "/Fe$exe" /link (Join-Path $zydisBin 'Zydis.lib') advapi32.lib 2>&1
    if ($LASTEXITCODE -ne 0) { $log | Write-Host; throw "patchdiff for ${w}ARM64 did not build." }
    Pass "patchdiff_${w}ARM64.exe (the ARM64 search, as x64 code)"
}

# The same tool as 32-bit code, for the 32-bit termsrv.dll builds in the corpus. A 64-bit Windows
# runs it; it needs the Win32 build of Zydis.
$out86 = Join-Path $Repo 'Release\PatchCheck'
$zydis86 = Join-Path $Repo 'zydis\msvc\bin\ReleaseX86'
$has86 = $false
if (Test-Path (Join-Path $zydis86 'Zydis.lib')) {
    New-Item -ItemType Directory -Force -Path $out86 | Out-Null
    Copy-Item (Join-Path $zydis86 'Zydis.dll') $out86 -Force
    $vsw = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    $vsPath = & $vsw -latest -products * -property installationPath
    $dev = Join-Path $vsPath 'Common7\Tools\VsDevCmd.bat'
    $envBackup = @{}; Get-ChildItem env: | Where-Object { $_.Name -match '^(VSCMD|VSINSTALLDIR|VCINSTALLDIR|VCToolsInstallDir|INCLUDE|LIB|LIBPATH|DevEnvDir|__VSCMD)' } | ForEach-Object { $envBackup[$_.Name] = $_.Value; Remove-Item "env:$($_.Name)" }
    foreach ($w in 'TermWrap', 'UmWrap', 'EndpWrap') {
        $exe86 = Join-Path $out86 "patchdiff_$w.exe"
        $defs86 = '/DNDEBUG'; if ($w -eq 'TermWrap') { $defs86 += ' /DHAS_REPORT' } else { $defs86 += ' /DHAS_WRAP_REPORT' }
        # A fresh cmd with only the system PATH, so the x64 environment above does not leak in
        $line = "set PATH=%SystemRoot%\System32;%SystemRoot%&& `"$dev`" -arch=x86 -host_arch=amd64 >nul 2>nul && cl.exe /nologo /O2 /MD /EHsc /std:c++17 $defs86 `"/I$Repo\zydis\include`" `"/I$Repo\zydis\dependencies\zycore\include`" `"/I$Repo\zydis\msvc`" `"$Repo\tools\PatchCheck\patchdiff.cpp`" `"$Repo\$w\Patch.cpp`" `"/Fo$out86/`" `"/Fe$exe86`" /link `"$zydis86\Zydis.lib`" advapi32.lib"
        $prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        $log = cmd /c $line 2>&1
        $code86 = $LASTEXITCODE
        $ErrorActionPreference = $prevEap
        if ($code86 -ne 0 -or -not (Test-Path $exe86)) { foreach ($k in $envBackup.Keys) { Set-Item "env:$k" $envBackup[$k] }; $log | Write-Host; throw "The 32-bit patchdiff for $w did not build." }
        Pass "patchdiff_$w.exe (x86)"
    }
    foreach ($k in $envBackup.Keys) { Set-Item "env:$k" $envBackup[$k] }
    $has86 = $true
} else {
    Write-Host '  skip the 32-bit patchdiff: Zydis for Win32 is not built (zydis\msvc\bin\ReleaseX86)'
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

function Invoke-PatchDiff([string]$Wrapper, [string]$Dll, [string]$Arch = 'x64') {
    # Returns the exit code and the changed regions as "0xRVA:length"
    $exe = switch ($Arch) {
        'x86' { Join-Path $out86 "patchdiff_$Wrapper.exe" }
        'arm64' { Join-Path $out "patchdiff_${Wrapper}ARM64.exe" }
        default { Join-Path $out "patchdiff_$Wrapper.exe" }
    }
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
    if ($b.arch -eq 'x86' -and -not $has86) { Write-Host "  skip $name (no 32-bit patchdiff)"; continue }
    $r = Invoke-PatchDiff $b.wrapper $path $b.arch
    $expected = @($b.regions)
    # Builds the engine handles only in part list the patches that are known to be missing
    $knownMissing = @(if ($b.PSObject.Properties['notApplied']) { $b.notApplied })
    $missing = @($r.NotApplied | ForEach-Object { ($_ -split ' ')[0] })
    if ($r.ExitCode -ne 0) { Fail "$name patchdiff exited with $($r.ExitCode)"; continue }
    if ($b.wrapper -ne 'TermWrap') {
        if (($r.Regions -join ' ') -eq ($expected -join ' ')) { Pass "$name ($($b.wrapper)) $($r.Regions.Count) regions as expected" }
        else {
            Fail "$name ($($b.wrapper)) patched regions changed"
            Write-Host "       expected: $($expected -join ' ')"
            Write-Host "       got     : $($r.Regions -join ' ')"
            $r.Lines | ForEach-Object { Write-Host "       $_" }
        }
        continue
    }
    if (($r.Regions -join ' ') -eq ($expected -join ' ') -and $r.Reported -eq 6 -and $knownMissing.Count -and (($missing | Sort-Object) -join ' ') -eq (($knownMissing | Sort-Object) -join ' ')) {
        Pass "$name $($r.Regions.Count) regions as expected; known to be missing: $($knownMissing -join ', ')"
    } elseif (($r.Regions -join ' ') -eq ($expected -join ' ') -and $r.Reported -eq 6 -and -not $r.NotApplied.Count) {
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

# ---- a change that is found but cannot be written
# patchdiff --readonly makes the mapped dll read-only, so every write fails. The wrapper must
# carry on without a crash, change nothing, and (TermWrap) report each patch as "write failed".
Write-Host "`nWrites that fail (the dll is made read-only)"
foreach ($t in @(@('TermWrap', 'termsrv.dll'), @('UmWrap', 'umrdp.dll'), @('EndpWrap', 'rdpendp.dll'))) {
    $b = @($manifest.builds | Where-Object { $_.wrapper -eq $t[0] -and $_.arch -eq 'x64' }) | Select-Object -Last 1
    $path = Join-Path (Join-Path $CacheDir $b.key) $b.file
    if (-not (Test-Path $path)) { Write-Host "  skip $($t[0]): $($b.file) $($b.version) is not in the cache"; continue }
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $lines = @(& (Join-Path $out "patchdiff_$($t[0]).exe") $path --readonly 2>&1 | ForEach-Object { "$_" })
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    $regions = @($lines | Where-Object { $_ -match 'RVA 0x' }).Count
    $complaints = @($lines | Where-Object { $_ -match 'could not be written' }).Count
    $writeFailed = @($lines | Where-Object { $_ -match 'report:\s+\S+\s+write failed' }).Count
    if ($code -ne 0) { $lines | ForEach-Object { Write-Host "       $_" }; Fail "$($t[0]): patchdiff --readonly exited with $code" }
    elseif ($regions -ne 0) { Fail "$($t[0]): $regions regions changed in a read-only dll" }
    elseif (-not $complaints) { Fail "$($t[0]): no write was attempted, so the test shows nothing" }
    elseif ($t[0] -eq 'TermWrap' -and $writeFailed -ne 6) { $lines | Where-Object { $_ -match 'report:' } | ForEach-Object { Write-Host "       $_" }; Fail "TermWrap: $writeFailed of 6 patches reported as write failed" }
    elseif ($t[0] -eq 'TermWrap') { Pass "TermWrap on $($b.file) $($b.version): nothing changed, all 6 patches reported as write failed" }
    else { Pass "$($t[0]) on $($b.file) $($b.version): nothing changed, $complaints failed write(s) noted" }
}

# ---- 4. the event log entry of UmWrap (only with -LogEvents)
if ($LogEvents) {
    Write-Host "`nEvent log entry of UmWrap"
    $umrdp = Join-Path $env:SystemRoot 'System32\umrdp.dll'
    $since = Get-Date
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $lines = @(& (Join-Path $out 'patchdiff_UmWrap.exe') $umrdp --log 2>&1 | ForEach-Object { "$_" })
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    $regions = @($lines | Where-Object { $_ -match 'RVA 0x' }).Count
    $event = $null
    for ($i = 0; $i -lt 20 -and -not $event; $i++) {
        $event = Get-WinEvent -LogName Application -FilterXPath "*[System[Provider[@Name='TermWrap'] and (EventID=11 or EventID=12 or EventID=13)]]" -MaxEvents 1 -ErrorAction SilentlyContinue | Where-Object { $_.TimeCreated -ge $since.AddSeconds(-2) }
        if (-not $event) { Start-Sleep -Milliseconds 500 }
    }
    if ($code -ne 0) { Fail "patchdiff_UmWrap --log exited with $code" }
    elseif (-not $event) { Fail 'UmWrap wrote no event' }
    else {
        $text = if ($event.Properties.Count) { [string]$event.Properties[0].Value } else { '' }
        ($text -split "`r?`n") | ForEach-Object { Write-Host "       $_" }
        $want = if ($regions -eq 2) { 11 } else { 12 }
        if ($event.Id -ne $want) { Fail "event $($event.Id), but $regions regions were patched (event $want expected)" }
        elseif ($text -notmatch '^umrdp\.dll \d+\.\d+\.\d+\.\d+: ' -or $text -notmatch 'PnpRedirection: ' -or $text -notmatch 'CameraRedirection: ') { Fail 'the event text is not as expected' }
        else { Pass "event $($event.Id) with the per-change report" }
    }
}

Write-Host ''
if ($failed) { Write-Host "$failed check(s) FAILED" -ForegroundColor Red; exit 1 }
Write-Host 'All checks passed'
exit 0
