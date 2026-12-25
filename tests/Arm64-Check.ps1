<#
    ARM64 check, for an ARM64 Windows machine (CI: the windows-11-arm runner).

    Builds patchdiff with the ARM64 search (TermWrapARM64\PatchARM64.cpp) and runs it on this
    machine's own termsrv.dll and on a DLL without the strings. A crash fails the check. What was
    patched and the per-patch report are printed. Nothing on the machine is changed.

    Run: powershell -ExecutionPolicy Bypass -File tests\Arm64-Check.ps1
#>
param([string]$Repo = (Split-Path $PSScriptRoot -Parent))
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2
$failed = 0

"Machine: $env:PROCESSOR_ARCHITECTURE, " + (Get-CimInstance Win32_OperatingSystem).Caption + ' ' + (Get-CimInstance Win32_OperatingSystem).Version

$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$vs = & $vswhere -latest -products * -property installationPath
if (-not $vs) { throw 'Visual Studio was not found.' }
$devcmd = Join-Path $vs 'Common7\Tools\VsDevCmd.bat'
$out = Join-Path $Repo 'ARM64\PatchCheck'
New-Item -ItemType Directory -Force -Path $out | Out-Null
$exe = Join-Path $out 'patchdiff_TermWrapARM64.exe'
$src = (Join-Path $Repo 'tools\PatchCheck\patchdiff.cpp'), (Join-Path $Repo 'TermWrapARM64\PatchARM64.cpp')
$built = $false
foreach ($hostArch in 'arm64', 'amd64') {
    $cmd = "`"$devcmd`" -arch=arm64 -host_arch=$hostArch >nul 2>nul && cl.exe /nologo /O2 /MD /EHsc /std:c++17 /DNDEBUG /DHAS_REPORT `"$($src[0])`" `"$($src[1])`" `"/Fo$out/`" `"/Fe$exe`" /link advapi32.lib"
    $prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $log = cmd /c $cmd 2>&1
    $buildCode = $LASTEXITCODE
    $ErrorActionPreference = $prevEap
    if ($buildCode -eq 0 -and (Test-Path $exe)) { $built = $true; "Built patchdiff for ARM64 (host tools: $hostArch)"; break }
    "Build with host tools $hostArch failed:"; $log | ForEach-Object { "    $_" }
}
if (-not $built) { throw 'patchdiff for ARM64 did not build.' }

function Invoke-PatchDiff([string]$Dll) {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $lines = @(& $exe $Dll 2>&1 | ForEach-Object { "$_" })
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    [pscustomobject]@{ ExitCode = $code; Lines = $lines; Regions = @($lines | Where-Object { $_ -match 'RVA 0x' }).Count }
}

# This machine's own file, and one more ARM64 build from Microsoft's symbol server
$targets = @(@{ Name = 'this machine'; Path = (Join-Path $env:SystemRoot 'System32\termsrv.dll') })
$extra = Join-Path $env:TEMP 'termserv-corpus\33857D0B24a000\termsrv.dll'
if (-not (Test-Path $extra)) {
    New-Item -ItemType Directory -Force -Path (Split-Path $extra) | Out-Null
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    try { Invoke-WebRequest -Uri 'https://msdl.microsoft.com/download/symbols/termsrv.dll/33857D0B24a000/termsrv.dll' -OutFile $extra -UseBasicParsing -TimeoutSec 180 } catch { "  could not download the extra build: $($_.Exception.Message)" }
}
if (Test-Path $extra) { $targets += @{ Name = 'from Microsoft'; Path = $extra } }

foreach ($t in $targets) {
    $ver = (Get-Item $t.Path).VersionInfo.FileVersionRaw
    "`ntermsrv.dll $ver ($($t.Name))"
    $r = Invoke-PatchDiff $t.Path
    $r.Lines | ForEach-Object { "    $_" }
    $notApplied = @($r.Lines | Where-Object { $_ -match 'report:' -and $_ -notmatch 'report:\s+\S+\s+applied' })
    if ($r.ExitCode -ne 0) { $failed++; "  FAIL patchdiff exited with $($r.ExitCode)" }
    elseif ($notApplied.Count) { $failed++; "  FAIL $($notApplied.Count) of the six patches not applied" }
    else { "  ok   $($r.Regions) regions, all six patches applied" }
}

"`nmstscax.dll (a DLL without the strings: must be left untouched, without a crash)"
$r = Invoke-PatchDiff (Join-Path $env:SystemRoot 'System32\mstscax.dll')
$r.Lines | Where-Object { $_ -match 'report|region' } | ForEach-Object { "    $_" }
if ($r.ExitCode -ne 0 -or $r.Regions -ne 0) { $failed++; "  FAIL exit $($r.ExitCode), $($r.Regions) regions" } else { '  ok   nothing patched' }

# UmWrap: the same kind of check for umrdp.dll (two policy checks become "allowed")
"`numrdp.dll (UmWrap for ARM64)"
$umExe = Join-Path $out 'patchdiff_UmWrapARM64.exe'
New-Item -ItemType Directory -Force -Path (Join-Path $out 'um') | Out-Null
$umCmd = "`"$devcmd`" -arch=arm64 -host_arch=arm64 >nul 2>nul && cl.exe /nologo /O2 /MD /EHsc /std:c++17 /DNDEBUG `"$($src[0])`" `"$Repo\UmWrapARM64\PatchARM64.cpp`" `"/Fo$out/um/`" `"/Fe$umExe`" /link advapi32.lib"
$prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
$umLog = cmd /c $umCmd 2>&1
$umCode = $LASTEXITCODE
$ErrorActionPreference = $prevEap
if ($umCode -ne 0 -or -not (Test-Path $umExe)) { $failed++; $umLog | ForEach-Object { "    $_" }; '  FAIL patchdiff for UmWrapARM64 did not build' }
else {
    $exe = $umExe
    $umrdp = Join-Path $env:SystemRoot 'System32\umrdp.dll'
    $r = Invoke-PatchDiff $umrdp
    $r.Lines | ForEach-Object { "    $_" }
    if ($r.ExitCode -ne 0 -or $r.Regions -ne 2) { $failed++; "  FAIL umrdp.dll $((Get-Item $umrdp).VersionInfo.FileVersionRaw): exit $($r.ExitCode), $($r.Regions) regions (2 expected)" }
    else { "  ok   umrdp.dll $((Get-Item $umrdp).VersionInfo.FileVersionRaw): 2 regions" }
    $r = Invoke-PatchDiff (Join-Path $env:SystemRoot 'System32\mstscax.dll')
    if ($r.ExitCode -ne 0 -or $r.Regions -ne 0) { $failed++; "  FAIL UmWrap on mstscax.dll: exit $($r.ExitCode), $($r.Regions) regions" } else { '  ok   UmWrap on mstscax.dll: nothing patched' }
}

if ($failed) { "`n$failed check(s) FAILED"; exit 1 }
"`nAll checks passed"
exit 0
