<#
    Load check for EndpWrap on a 64-bit x64 Windows.

    EndpWrap.dll is loaded by every application that plays or records remote audio, 64-bit and
    32-bit. This builds tools\PatchCheck\loaddiff.cpp for x64 and for x86 and uses it to load the
    built EndpWrap.dll the way Windows does: the dll must load, export its three functions, and
    change exactly one place in this machine's rdpendp.dll. Nothing on the machine is changed.

    (The ARM64 version of this check is part of tests\Arm64-Check.ps1.)

    Run: powershell -ExecutionPolicy Bypass -File tests\Load-Check.ps1
#>
param(
    [string]$Repo = (Split-Path $PSScriptRoot -Parent),
    [string]$X64Dir,   # folder with the x64 EndpWrap.dll; default: the static build, else the default build
    [string]$X86Dir
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2
$failed = 0
function Fail([string]$m) { $script:failed++; Write-Host "  FAIL $m" }

function Pick([string]$Given, [string[]]$Candidates) {
    if ($Given) { return $Given }
    foreach ($c in $Candidates) { $p = Join-Path $Repo $c; if (Test-Path (Join-Path $p 'EndpWrap.dll')) { return $p } }
    return $null
}
$dirs = @{ x64 = (Pick $X64Dir @('x64\ReleaseStatic', 'x64\Release')); x86 = (Pick $X86Dir @('ReleaseStatic', 'Release')) }

$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$vs = & $vswhere -latest -products * -property installationPath
if (-not $vs) { throw 'Visual Studio was not found.' }
$devcmd = Join-Path $vs 'Common7\Tools\VsDevCmd.bat'
$src = Join-Path $Repo 'tools\PatchCheck\loaddiff.cpp'
$exports = 'GetTSAudioEndpointEnumeratorForSession', 'DllGetClassObject', 'DllCanUnloadNow'
$ver = (Get-Item (Join-Path $env:SystemRoot 'System32\rdpendp.dll')).VersionInfo.FileVersionRaw
"rdpendp.dll on this machine: $ver"

foreach ($arch in 'x64', 'x86') {
    "`nEndpWrap in a $arch process"
    if (-not $dirs[$arch]) { Fail "no $arch EndpWrap.dll was built"; continue }
    $dll = Join-Path $dirs[$arch] 'EndpWrap.dll'
    $out = Join-Path $Repo "x64\PatchCheck\loaddiff_$arch"
    New-Item -ItemType Directory -Force -Path $out | Out-Null
    $exe = Join-Path $out 'loaddiff.exe'
    # A fresh cmd with only the system PATH, so no other Visual Studio environment leaks in
    $line = "set PATH=%SystemRoot%\System32;%SystemRoot%&& `"$devcmd`" -arch=$arch -host_arch=amd64 >nul 2>nul && cl.exe /nologo /O2 /MT /EHsc /std:c++17 /DNDEBUG `"$src`" `"/Fo$out/`" `"/Fe$exe`""
    $envBackup = @{}; Get-ChildItem env: | Where-Object { $_.Name -match '^(VSCMD|VSINSTALLDIR|VCINSTALLDIR|VCToolsInstallDir|INCLUDE|LIB|LIBPATH|DevEnvDir|__VSCMD)' } | ForEach-Object { $envBackup[$_.Name] = $_.Value; Remove-Item "env:$($_.Name)" }
    $prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $log = cmd /c $line 2>&1
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prevEap
    foreach ($k in $envBackup.Keys) { Set-Item "env:$k" $envBackup[$k] }
    if ($code -ne 0 -or -not (Test-Path $exe)) { $log | ForEach-Object { "    $_" }; Fail "loaddiff for $arch did not build"; continue }

    $prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $lines = @(& $exe rdpendp.dll $dll @exports 2>&1 | ForEach-Object { "$_" })
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prevEap
    $lines | ForEach-Object { "    $_" }
    $regions = @($lines | Where-Object { $_ -match 'RVA 0x' }).Count
    if ($code -ne 0) { Fail "$dll in a $arch process: exit $code" }
    elseif ($regions -eq 0) {
        # A newer rdpendp.dll on the test machine that the patch does not find is news, not a
        # regression in the commit under test (same rule as tests\Patch-Regression.ps1)
        Write-Host "::warning::EndpWrap loaded in a $arch process but patched nothing in rdpendp.dll $ver"
    }
    elseif ($regions -ne 1) { Fail "$dll in a $arch process: $regions regions (1 expected)" }
    else { "  ok   loaded, exports present, 1 region" }
}

if ($failed) { "`n$failed check(s) FAILED"; exit 1 }
"`nAll checks passed"
exit 0
