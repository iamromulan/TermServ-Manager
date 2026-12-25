<#
    ARM64 check, for an ARM64 Windows machine (CI: the windows-11-arm runner).

    For each wrapper (TermWrap, UmWrap, EndpWrap) it builds patchdiff with that wrapper's ARM64
    search and runs it, as native ARM64 code, on:
      - this machine's own termsrv.dll / umrdp.dll / rdpendp.dll
      - the ARM64 builds pinned in tests\corpus\manifest.json (downloaded from Microsoft); the
        changed regions must match the manifest
      - a DLL without the strings, which must be left untouched

    Then two things only a real ARM64 machine can show:
      - UmWrap writes its event log entry (one entry is added to this machine's Application log)
      - the built EndpWrap.dll loads into an ARM64 process and into an x64 process (it is an
        ARM64X file) and patches both copies of the check in rdpendp.dll

    A crash fails the check. Apart from that one event log entry, nothing on the machine is changed.

    Run: powershell -ExecutionPolicy Bypass -File tests\Arm64-Check.ps1
#>
param(
    [string]$Repo = (Split-Path $PSScriptRoot -Parent),
    [string]$EndpWrapDll,    # default: the static build if it exists, else the default build
    [string]$CacheDir = (Join-Path $env:TEMP 'termserv-corpus')
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2
$failed = 0
function Fail([string]$m) { $script:failed++; "  FAIL $m" }

"Machine: $env:PROCESSOR_ARCHITECTURE, " + (Get-CimInstance Win32_OperatingSystem).Caption + ' ' + (Get-CimInstance Win32_OperatingSystem).Version

$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$vs = & $vswhere -latest -products * -property installationPath
if (-not $vs) { throw 'Visual Studio was not found.' }
$devcmd = Join-Path $vs 'Common7\Tools\VsDevCmd.bat'
$out = Join-Path $Repo 'ARM64\PatchCheck'
$patchdiff = Join-Path $Repo 'tools\PatchCheck\patchdiff.cpp'
$loaddiff = Join-Path $Repo 'tools\PatchCheck\loaddiff.cpp'
$sys32 = Join-Path $env:SystemRoot 'System32'
$wrong = Join-Path $sys32 'mstscax.dll'
$manifest = Get-Content (Join-Path $PSScriptRoot 'corpus\manifest.json') -Raw | ConvertFrom-Json

# Compile a small test program for the given target. Returns the exe path, or $null.
function Build-Tool([string]$Name, [string[]]$Sources, [string]$Arch = 'arm64', [string[]]$Defines = @()) {
    $dir = Join-Path $out $Name
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $exe = Join-Path $dir "$Name.exe"
    $srcArgs = ($Sources | ForEach-Object { "`"$_`"" }) -join ' '
    $defArgs = (@('/DNDEBUG') + $Defines) -join ' '
    foreach ($hostArch in 'arm64', 'amd64', 'x86') {
        $cmd = "`"$devcmd`" -arch=$Arch -host_arch=$hostArch >nul 2>nul && cl.exe /nologo /O2 /MT /EHsc /std:c++17 $defArgs $srcArgs `"/Fo$dir/`" `"/Fe$exe`" /link advapi32.lib"
        $prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        $log = cmd /c $cmd 2>&1
        $code = $LASTEXITCODE
        $ErrorActionPreference = $prevEap
        if ($code -eq 0 -and (Test-Path $exe)) { "  built $Name for $Arch (host tools: $hostArch)" | Out-Host; return $exe }
        "  build of $Name for $Arch with host tools $hostArch failed:" | Out-Host
        $log | ForEach-Object { "      $_" } | Out-Host
    }
    return $null
}

function Invoke-Tool([string]$Exe, [string[]]$Arguments) {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $lines = @(& $Exe @Arguments 2>&1 | ForEach-Object { "$_" })
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    $regions = @($lines | ForEach-Object { if ($_ -match 'RVA (0x[0-9A-F]+) len\s+(\d+)') { "$($Matches[1]):$($Matches[2])" } })
    # TermWrap's per-patch report: every patch that is not "applied"
    $missing = @($lines | ForEach-Object { if ($_ -match 'report:\s+(\S+)\s+(.+?)\s*$' -and $Matches[2] -notmatch '^applied') { $Matches[1] } })
    [pscustomobject]@{ ExitCode = $code; Lines = $lines; Regions = $regions; Missing = $missing }
}

# The pinned ARM64 builds of one wrapper's target
function Test-Corpus([string]$Wrapper, [string]$Exe) {
    foreach ($b in @($manifest.builds | Where-Object { $_.arch -eq 'arm64' -and $_.wrapper -eq $Wrapper })) {
        $name = "$($b.file) $($b.version) (pinned)"
        $path = Join-Path (Join-Path $CacheDir $b.key) $b.file
        if (-not (Test-Path $path)) {
            New-Item -ItemType Directory -Force -Path (Split-Path $path) | Out-Null
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            try { Invoke-WebRequest -Uri "https://msdl.microsoft.com/download/symbols/$($b.file)/$($b.key)/$($b.file)" -OutFile $path -UseBasicParsing -TimeoutSec 180 }
            catch { Fail "$name could not be downloaded ($($_.Exception.Message))"; continue }
        }
        $sha = (Get-FileHash $path -Algorithm SHA256).Hash
        if ($sha -ne $b.sha256) { Remove-Item $path -Force; Fail "$name has the wrong SHA-256 ($sha); the cached file was removed"; continue }
        $r = Invoke-Tool $Exe @($path)
        $expected = @($b.regions) -join ' '
        $got = $r.Regions -join ' '
        if ($r.ExitCode -ne 0) { Fail "$name patchdiff exited with $($r.ExitCode)" }
        elseif ($got -ne $expected -or $r.Missing.Count) {
            Fail "$name patched regions changed$(if ($r.Missing.Count) { "; not applied: $($r.Missing -join ', ')" })"
            "       expected: $expected"
            "       got     : $got"
            $r.Lines | ForEach-Object { "       $_" }
        }
        else { "  ok   $name $($r.Regions.Count) regions as expected" }
    }
}

# ---- TermWrap
"`nTermWrap for ARM64"
$exe = Build-Tool 'patchdiff_TermWrapARM64' @($patchdiff, (Join-Path $Repo 'TermWrapARM64\PatchARM64.cpp')) 'arm64' @('/DHAS_REPORT')
if (-not $exe) { throw 'patchdiff for ARM64 did not build.' }
$termsrv = Join-Path $sys32 'termsrv.dll'
"termsrv.dll $((Get-Item $termsrv).VersionInfo.FileVersionRaw) (this machine)"
$r = Invoke-Tool $exe @($termsrv)
$r.Lines | ForEach-Object { "    $_" }
if ($r.ExitCode -ne 0) { Fail "patchdiff exited with $($r.ExitCode)" }
elseif ($r.Missing.Count) { Fail "not applied: $($r.Missing -join ', ')" }
else { "  ok   $($r.Regions.Count) regions, all six patches applied" }
Test-Corpus 'TermWrap' $exe
$r = Invoke-Tool $exe @($wrong)
if ($r.ExitCode -ne 0 -or $r.Regions.Count -ne 0) { Fail "TermWrap on mstscax.dll: exit $($r.ExitCode), $($r.Regions.Count) regions" } else { '  ok   TermWrap on mstscax.dll (no strings): nothing patched' }

# ---- UmWrap: two policy checks become "allowed"
"`nUmWrap for ARM64"
$exe = Build-Tool 'patchdiff_UmWrapARM64' @($patchdiff, (Join-Path $Repo 'UmWrapARM64\PatchARM64.cpp')) 'arm64' @('/DHAS_WRAP_REPORT')
if (-not $exe) { Fail 'patchdiff for UmWrapARM64 did not build' }
else {
    $umrdp = Join-Path $sys32 'umrdp.dll'
    $ver = (Get-Item $umrdp).VersionInfo.FileVersionRaw
    $since = Get-Date
    $r = Invoke-Tool $exe @($umrdp, '--log')
    $r.Lines | ForEach-Object { "    $_" }
    if ($r.ExitCode -ne 0 -or $r.Regions.Count -ne 2) { Fail "umrdp.dll ${ver}: exit $($r.ExitCode), $($r.Regions.Count) regions (2 expected)" }
    else { "  ok   umrdp.dll ${ver} (this machine): 2 regions" }
    $event = $null
    for ($i = 0; $i -lt 20 -and -not $event; $i++) {
        $event = Get-WinEvent -LogName Application -FilterXPath "*[System[Provider[@Name='TermWrap'] and (EventID=11 or EventID=12 or EventID=13)]]" -MaxEvents 1 -ErrorAction SilentlyContinue | Where-Object { $_.TimeCreated -ge $since.AddSeconds(-2) }
        if (-not $event) { Start-Sleep -Milliseconds 500 }
    }
    if (-not $event) { Fail 'UmWrap wrote no event' }
    else {
        $text = if ($event.Properties.Count) { [string]$event.Properties[0].Value } else { '' }
        ($text -split "`r?`n") | ForEach-Object { "       $_" }
        if ($event.Id -eq 11 -and $text -match '^umrdp\.dll \d+\.\d+\.\d+\.\d+: ' -and $text -match 'PnpRedirection: applied' -and $text -match 'CameraRedirection: applied') { '  ok   event 11 with the per-change report' }
        else { Fail "event $($event.Id), or its text, is not as expected" }
    }
    Test-Corpus 'UmWrap' $exe
    $r = Invoke-Tool $exe @($wrong)
    if ($r.ExitCode -ne 0 -or $r.Regions.Count -ne 0) { Fail "UmWrap on mstscax.dll: exit $($r.ExitCode), $($r.Regions.Count) regions" } else { '  ok   UmWrap on mstscax.dll (no strings): nothing patched' }
}

# ---- EndpWrap: rdpendp.dll holds the audio capture check twice, as ARM64 and as ARM64EC code
"`nEndpWrap for ARM64"
$rdpendp = Join-Path $sys32 'rdpendp.dll'
$ver = (Get-Item $rdpendp).VersionInfo.FileVersionRaw
$exe = Build-Tool 'patchdiff_EndpWrapARM64' @($patchdiff, (Join-Path $Repo 'EndpWrapARM64\PatchARM64.cpp')) 'arm64' @('/DHAS_WRAP_REPORT')
if (-not $exe) { Fail 'patchdiff for EndpWrapARM64 did not build' }
else {
    $r = Invoke-Tool $exe @($rdpendp)
    $r.Lines | ForEach-Object { "    $_" }
    if ($r.ExitCode -ne 0 -or $r.Regions.Count -ne 2) { Fail "rdpendp.dll ${ver}: exit $($r.ExitCode), $($r.Regions.Count) regions (2 expected: the ARM64 and the ARM64EC copy)" }
    else { "  ok   rdpendp.dll ${ver} (this machine): 2 regions" }
    Test-Corpus 'EndpWrap' $exe
    $r = Invoke-Tool $exe @($wrong)
    if ($r.ExitCode -ne 0 -or $r.Regions.Count -ne 0) { Fail "EndpWrap on mstscax.dll: exit $($r.ExitCode), $($r.Regions.Count) regions" } else { '  ok   EndpWrap on mstscax.dll (no strings): nothing patched' }
}

if (-not $EndpWrapDll) {
    $EndpWrapDll = Join-Path $Repo 'ARM64EC\ReleaseStatic\EndpWrap.dll'
    if (-not (Test-Path $EndpWrapDll)) { $EndpWrapDll = Join-Path $Repo 'ARM64EC\Release\EndpWrap.dll' }
}
"`nThe built EndpWrap.dll, loaded for real: $EndpWrapDll"
if (-not (Test-Path $EndpWrapDll)) { Fail 'EndpWrap.dll for ARM64 was not built' }
else {
    $dumpbin = Get-ChildItem (Join-Path $vs 'VC\Tools\MSVC\*\bin\Host*\*\dumpbin.exe') | Select-Object -Last 1
    $machine = @(& $dumpbin.FullName /nologo /headers $EndpWrapDll | Where-Object { $_ -match 'machine \(' })
    "    $($machine -join ' ')".TrimEnd()
    if (($machine -join ' ') -match 'ARM64X') { '  ok   it is an ARM64X file' } else { Fail 'it is not an ARM64X file, so x64 applications could not load it' }
    $exports = 'GetTSAudioEndpointEnumeratorForSession', 'DllGetClassObject', 'DllCanUnloadNow'
    foreach ($arch in 'arm64', 'x64') {
        $exe = Build-Tool "loaddiff_$arch" @($loaddiff) $arch
        if (-not $exe) { Fail "loaddiff for $arch did not build"; continue }
        $r = Invoke-Tool $exe (@('rdpendp.dll', $EndpWrapDll) + $exports)
        $r.Lines | ForEach-Object { "    $_" }
        if ($r.ExitCode -ne 0) { Fail "in a $arch process: exit $($r.ExitCode)" }
        elseif ($r.Regions.Count -ne 2) { Fail "in a $arch process: $($r.Regions.Count) regions (2 expected)" }
        else { "  ok   in a $arch process: loaded, exports present, 2 regions" }
    }
}

if ($failed) { "`n$failed check(s) FAILED"; exit 1 }
"`nAll checks passed"
exit 0
