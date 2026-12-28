<#
    Live install test, for a throwaway machine (CI runners). DO NOT run it on a machine you care
    about: it installs into the real Remote Desktop service, restarts that service (which drops
    every Remote Desktop session), and uninstalls again.

    It runs SetupMenu.cmd the way a person would (through cmd) and checks what only a real
    machine can show:
      - TermService starts with the DLL as its ServiceDll and has it loaded
      - the engine itself, inside the service, reports every patch as applied (event 1)
      - with -Extras All: UmRdpService has UmWrap loaded and UmWrap reports both changes made
        (event 11); EndpWrap is in the system folders, Windows points at it, and it loads into
        a 64-bit and a 32-bit process
      - uninstall puts everything back to stock and the services run again

    -Setup   the SetupMenu.cmd to test. Default: setup\SetupMenu.cmd of this repository, which
             installs from the repository's build output. Give the one in an unpacked release
             to test a release.
    -Source  passed on to the script (a folder with the dlls). Default: none.
    -Tag     passed on to the script: the release to download when it has no dlls beside it.
    -Firewall  passed on to the script (Keep, Open, Closed). It matters only where Windows has no
             Remote Desktop firewall rule of its own (Home): the setup's rule must be there
             after -Firewall Open and must not be there otherwise.
    -UpdateTag  after the install, also run "-Action Update -Tag <this>" and check that the
             release was installed over the first install, with the same parts. Downloads it.

    Run: powershell -ExecutionPolicy Bypass -File tests\Live-Install.ps1 -IUnderstand
#>
param(
    [switch]$IUnderstand,
    [string]$Setup,
    [string]$Source,
    [ValidateSet('Auto', 'All', 'None')]
    [string]$Extras = 'Auto',
    [switch]$WithUmWrap,
    [ValidateSet('Keep', 'Open', 'Closed')]
    [string]$Firewall = 'Keep',
    [string]$Tag,
    [string]$UpdateTag,
    [string]$Repo = (Split-Path $PSScriptRoot -Parent)
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2
if (-not $IUnderstand) { throw 'This restarts the Remote Desktop service. Pass -IUnderstand on a throwaway machine.' }
$failed = 0
function Fail([string]$m) { $script:failed++; Write-Host "  FAIL $m" }
function Pass([string]$m) { Write-Host "  ok   $m" }
if (-not $Setup) { $Setup = Join-Path $Repo 'setup\SetupMenu.cmd' }
$Setup = (Resolve-Path -LiteralPath $Setup).Path
$sys32 = Join-Path $env:SystemRoot 'System32'
$sysWow = Join-Path $env:SystemRoot 'SysWOW64'
$is64 = [Environment]::Is64BitOperatingSystem
$params = 'HKLM:\SYSTEM\CurrentControlSet\Services\TermService\Parameters'
$umParams = 'HKLM:\SYSTEM\CurrentControlSet\Services\UmRdpService\Parameters'
$rdpTcp = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp'
function Get-Raw([string]$Key, [string]$Name) { (Get-Item $Key).GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) }

function Invoke-Setup([string]$Arguments) {
    # Through cmd, as a double-click or a command line does. Returns the exit code.
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    cmd /c "`"$Setup`" $Arguments" 2>&1 | ForEach-Object { Write-Host "    $_" }
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    return $code
}

$os = Get-CimInstance Win32_OperatingSystem
$svc = Get-CimInstance Win32_Service -Filter "Name='TermService'"
"Machine: $env:PROCESSOR_ARCHITECTURE, $($os.Caption) $($os.Version)"
"Script: $Setup"
"termsrv.dll: " + (Get-Item (Join-Path $sys32 'termsrv.dll')).VersionInfo.FileVersionRaw
"TermService before: $($svc.State), start mode $($svc.StartMode), ServiceDll = $(Get-Raw $params 'ServiceDll')"
"Remote Desktop enabled: " + ((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server').fDenyTSConnections -eq 0)
if ($svc.StartMode -eq 'Disabled') { Set-Service TermService -StartupType Manual; 'TermService was disabled; set to Manual for the test' }
$started = Get-Date

# What this run is expected to install
$wantUm = [bool]$WithUmWrap -or $Extras -eq 'All'
$wantEndp = $Extras -eq 'All'
if ($wantUm) {
    # UmWrap can only be checked where UmRdpService starts at all
    try {
        $umSvc = Get-Service UmRdpService
        if ($umSvc.StartType -eq 'Disabled') { Set-Service UmRdpService -StartupType Manual }
        if ($umSvc.Status -ne 'Running') { Start-Service UmRdpService }
        (Get-Service UmRdpService).WaitForStatus('Running', [TimeSpan]::FromSeconds(20))
        'UmRdpService runs on stock'
    } catch { Fail "UmRdpService does not start on this machine without UmWrap either ($($_.Exception.Message))"; $wantUm = $false }
}

"`n=== Install"
$setupArgs = "-Action Install -Extras $Extras"
if ($WithUmWrap) { $setupArgs += ' -WithUmWrap' }
if ($Firewall -ne 'Keep') { $setupArgs += " -Firewall $Firewall" }
if ($Source) { $setupArgs += " -Source '$Source'" }
if ($Tag) { $setupArgs += " -Tag '$Tag'" }
$code = Invoke-Setup $setupArgs
if ($code -ne 0) { Fail "the setup script reported a failed install (exit code $code)" } else { Pass 'the setup script reports success' }

$dll = Get-Raw $params 'ServiceDll'
if ($dll -match 'TermWrap\.dll$') { Pass "ServiceDll = $dll" } else { Fail "ServiceDll is $dll" }
$svc = Get-CimInstance Win32_Service -Filter "Name='TermService'"
if ($svc.State -eq 'Running') { Pass "TermService is running (PID $($svc.ProcessId))" } else { Fail "TermService is $($svc.State)" }
$loaded = @()
if ($svc.ProcessId) { $loaded = @(Get-Process -Id $svc.ProcessId -Module -ErrorAction SilentlyContinue | Where-Object { $_.ModuleName -ieq 'TermWrap.dll' }) }
if ($loaded.Count) { Pass "TermWrap.dll is loaded in the service: $($loaded[0].FileName)" } else { Fail 'TermWrap.dll is not loaded in the service' }
$installDir = Split-Path ([Environment]::ExpandEnvironmentVariables([string]$dll)) -Parent
if (Test-Path -LiteralPath (Join-Path $installDir 'SetupMenu.cmd')) { Pass "SetupMenu.cmd is in the install folder ($installDir)" } else { Fail "SetupMenu.cmd is not in $installDir" }

# Can other computers reach it? Windows Home has no Remote Desktop firewall rule: there the setup
# adds its own only when asked to (-Firewall Open), and never where Windows has its own.
function Test-Firewall([string]$When) {
    $builtinRule = @(Get-NetFirewallRule -Name 'RemoteDesktop-UserMode-In-TCP' -ErrorAction SilentlyContinue)
    $ownRule = @(Get-NetFirewallRule -Name 'TermWrap-RemoteDesktop-In-*' -ErrorAction SilentlyContinue)
    if ($builtinRule.Count) {
        if ($ownRule.Count) { Fail "$When the setup has a firewall rule of its own although Windows has one" }
        else { Pass "$When Windows has its own Remote Desktop firewall rule (enabled: $($builtinRule[0].Enabled)); the setup left it alone" }
    }
    elseif ($Firewall -eq 'Open') {
        if ($ownRule.Count -eq 2 -and @($ownRule | Where-Object { $_.Enabled -ne 'True' }).Count -eq 0) { Pass "$When this Windows has no Remote Desktop firewall rule of its own: the setup's rule is there, as asked" }
        else { Fail "$When the setup's firewall rule was asked for and is not there" }
    }
    elseif ($ownRule.Count) { Fail "$When the setup has a firewall rule that nobody asked for" }
    else { Pass "$When this Windows has no Remote Desktop firewall rule of its own, and none was added: nobody asked for one" }
}
Test-Firewall 'after the install:'

# What the engine says from inside the service
$event = $null
for ($i = 0; $i -lt 20 -and -not $event; $i++) {
    $event = Get-WinEvent -LogName Application -FilterXPath "*[System[Provider[@Name='TermWrap'] and (EventID=1 or EventID=2 or EventID=3)]]" -MaxEvents 1 -ErrorAction SilentlyContinue | Where-Object { $_.TimeCreated -ge $started }
    if (-not $event) { Start-Sleep -Milliseconds 500 }
}
if (-not $event) { Fail 'the service wrote no TermWrap event' }
else {
    $text = if ($event.Properties.Count) { [string]$event.Properties[0].Value } else { '' }
    ($text -split "`r?`n") | ForEach-Object { "    $_" }
    if ($event.Id -eq 1) { Pass 'event 1: the engine, inside the service, applied every patch' } else { Fail "event $($event.Id): not every patch was applied" }
}

if ($wantUm) {
    "`n=== UmWrap in UmRdpService"
    $umDll = Get-Raw $umParams 'ServiceDll'
    if ($umDll -match 'UmWrap\.dll$') { Pass "ServiceDll = $umDll" } else { Fail "UmRdpService ServiceDll is $umDll" }
    $umSvc = Get-CimInstance Win32_Service -Filter "Name='UmRdpService'"
    if ($umSvc.State -eq 'Running') { Pass "UmRdpService is running (PID $($umSvc.ProcessId))" } else { Fail "UmRdpService is $($umSvc.State)" }
    $umLoaded = @()
    if ($umSvc.ProcessId) { $umLoaded = @(Get-Process -Id $umSvc.ProcessId -Module -ErrorAction SilentlyContinue | Where-Object { $_.ModuleName -ieq 'UmWrap.dll' }) }
    if ($umLoaded.Count) { Pass "UmWrap.dll is loaded in the service: $($umLoaded[0].FileName)" } else { Fail 'UmWrap.dll is not loaded in the service' }
    $umEvent = $null
    for ($i = 0; $i -lt 20 -and -not $umEvent; $i++) {
        $umEvent = Get-WinEvent -LogName Application -FilterXPath "*[System[Provider[@Name='TermWrap'] and (EventID=11 or EventID=12 or EventID=13)]]" -MaxEvents 1 -ErrorAction SilentlyContinue | Where-Object { $_.TimeCreated -ge $started }
        if (-not $umEvent) { Start-Sleep -Milliseconds 500 }
    }
    if (-not $umEvent) { Fail 'the service wrote no UmWrap event' }
    else {
        $text = if ($umEvent.Properties.Count) { [string]$umEvent.Properties[0].Value } else { '' }
        ($text -split "`r?`n") | ForEach-Object { "    $_" }
        if ($umEvent.Id -eq 11) { Pass 'event 11: UmWrap, inside the service, made both changes' } else { Fail "event $($umEvent.Id): UmWrap did not make both changes" }
    }
}

if ($wantEndp) {
    "`n=== EndpWrap"
    $audio = Get-Raw $rdpTcp 'AudioEnumeratorDll'
    if ($audio -ieq 'EndpWrap.dll') { Pass 'AudioEnumeratorDll = EndpWrap.dll' } else { Fail "AudioEnumeratorDll is $audio" }
    # Loading it is what every program with remote audio does. One process per kind of program:
    # this PowerShell (the machine's own architecture) and the 32-bit PowerShell.
    $loader = Join-Path $env:TEMP 'endpwrap-load-check.ps1'
    Set-Content -LiteralPath $loader -Encoding ASCII -Value @'
Add-Type -Namespace T -Name N -MemberDefinition '[DllImport("kernel32", SetLastError = true, CharSet = CharSet.Unicode)] public static extern IntPtr LoadLibraryW(string p);'
$h = [T.N]::LoadLibraryW('EndpWrap.dll')
if ($h -eq [IntPtr]::Zero) { 'not loaded'; exit 1 }
$m = @(Get-Process -Id $PID -Module | Where-Object { $_.ModuleName -ieq 'EndpWrap.dll' -or $_.ModuleName -ieq 'rdpendp.dll' } | ForEach-Object { $_.FileName })
'loaded in a ' + $(if ([Environment]::Is64BitProcess) { '64-bit' } else { '32-bit' }) + ' process: ' + ($m -join ', ')
exit 0
'@
    $hosts = @(, @('a process of this machine''s own kind', (Join-Path $sys32 'WindowsPowerShell\v1.0\powershell.exe')))
    if ($is64) { $hosts += , @('a 32-bit process', (Join-Path $sysWow 'WindowsPowerShell\v1.0\powershell.exe')) }
    foreach ($h in $hosts) {
        $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        $out = @(& $h[1] -NoProfile -ExecutionPolicy Bypass -File $loader 2>&1 | ForEach-Object { "$_" })
        $loadCode = $LASTEXITCODE
        $ErrorActionPreference = $prev
        if ($loadCode -eq 0 -and ($out -join ' ') -match 'EndpWrap\.dll' -and ($out -join ' ') -match 'rdpendp\.dll') { Pass "EndpWrap.dll loads in $($h[0]), and brings rdpendp.dll with it ($($out -join ' '))" }
        else { Fail "EndpWrap.dll in $($h[0]): $($out -join ' ')" }
    }
}

if ($UpdateTag) {
    "`n=== Update to $UpdateTag"
    $umKey = 'HKLM:\SYSTEM\CurrentControlSet\Services\UmRdpService\Parameters'
    $tcpKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp'
    $umBefore = [string](Get-Raw $umKey 'ServiceDll')
    $audioBefore = [string](Get-Raw $tcpKey 'AudioEnumeratorDll')
    $listenBefore = @(Get-NetTCPConnection -State Listen -LocalPort 3389 -ErrorAction SilentlyContinue).Count -gt 0
    $code = Invoke-Setup '-Action CheckUpdate'
    if ($code -eq 0 -or $code -eq 2) { Pass "CheckUpdate answered (exit code ${code}: $(if ($code -eq 2) { 'an update is available' } else { 'nothing newer' }))" } else { Fail "CheckUpdate failed (exit code $code)" }
    $code = Invoke-Setup "-Action Update -Tag '$UpdateTag'"
    if ($code -ne 0) { Fail "the setup script reported a failed update (exit code $code)" } else { Pass 'the setup script reports a successful update' }
    $dll = Get-Raw $params 'ServiceDll'
    if ($dll -match 'TermWrap\.dll$') { Pass "ServiceDll = $dll" } else { Fail "ServiceDll is $dll after the update" }
    $path = [Environment]::ExpandEnvironmentVariables([string]$dll)
    $ver = if (Test-Path -LiteralPath $path) { ([string](Get-Item -LiteralPath $path).VersionInfo.ProductVersion).Trim() } else { 'no file' }
    if ($ver -eq $UpdateTag) { Pass "the installed engine says it is $ver" } else { Fail "the installed engine says it is $ver, not $UpdateTag" }
    Test-Firewall 'after the update:'
    $svc = Get-CimInstance Win32_Service -Filter "Name='TermService'"
    $loaded = @()
    if ($svc.ProcessId) { $loaded = @(Get-Process -Id $svc.ProcessId -Module -ErrorAction SilentlyContinue | Where-Object { $_.ModuleName -ieq 'TermWrap.dll' }) }
    if ($svc.State -eq 'Running' -and $loaded.Count) { Pass "TermService is running with TermWrap.dll loaded (PID $($svc.ProcessId))" } else { Fail "after the update TermService is $($svc.State), TermWrap.dll loaded: $([bool]$loaded.Count)" }
    $deadline = (Get-Date).AddSeconds($(if ($listenBefore) { 30 } else { 0 }))
    do { $listening = @(Get-NetTCPConnection -State Listen -LocalPort 3389 -ErrorAction SilentlyContinue).Count -gt 0; if (-not $listening) { Start-Sleep -Seconds 2 } } until ($listening -or (Get-Date) -gt $deadline)
    if (-not $listenBefore) { "  (Remote Desktop was not listening on port 3389 before the update either: not checked)" }
    elseif ($listening) { Pass 'Remote Desktop is listening' } else { Fail 'Remote Desktop is not listening after the update' }
    $umAfter = [string](Get-Raw $umKey 'ServiceDll')
    $audioAfter = [string](Get-Raw $tcpKey 'AudioEnumeratorDll')
    if ($umAfter -eq $umBefore -and $audioAfter -eq $audioBefore) { Pass "the same parts are installed as before (UmRdpService: $umAfter; audio: $audioAfter)" }
    else { Fail "the parts changed. UmRdpService: $umBefore -> $umAfter; audio: $audioBefore -> $audioAfter" }
}

"`n=== Uninstall"
$code = Invoke-Setup '-Action Uninstall'
if ($code -ne 0) { Fail "the setup script reported a failed uninstall (exit code $code)" }
$dll = Get-Raw $params 'ServiceDll'
if ($dll -ieq '%SystemRoot%\System32\termsrv.dll') { Pass 'ServiceDll is stock again' } else { Fail "ServiceDll is $dll after uninstall" }
if (@(Get-NetFirewallRule -Name 'TermWrap-RemoteDesktop-In-*' -ErrorAction SilentlyContinue).Count) { Fail "the setup's own firewall rules are still there" } else { Pass "none of the setup's own firewall rules are left" }
$svc = Get-CimInstance Win32_Service -Filter "Name='TermService'"
if ($svc.State -eq 'Running') { Pass 'TermService is running on stock' } else { Fail "TermService is $($svc.State) after uninstall" }
if ($wantUm) {
    $umDll = Get-Raw $umParams 'ServiceDll'
    if ($umDll -ieq '%SystemRoot%\System32\umrdp.dll') { Pass 'UmRdpService ServiceDll is stock again' } else { Fail "UmRdpService ServiceDll is $umDll after uninstall" }
}
if ($wantEndp) {
    $audio = Get-Raw $rdpTcp 'AudioEnumeratorDll'
    if ($audio -ieq 'rdpendp.dll') { Pass 'AudioEnumeratorDll is stock again' } else { Fail "AudioEnumeratorDll is $audio after uninstall" }
    $left = @(@($sys32) + @(if ($is64) { $sysWow }) | ForEach-Object { Join-Path $_ 'EndpWrap.dll' } | Where-Object { Test-Path -LiteralPath $_ })
    if ($left.Count) { Fail "still there after uninstall: $($left -join ', ')" } else { Pass 'EndpWrap.dll is gone from the system folders' }
}
if (Test-Path -LiteralPath $installDir) { Fail "$installDir is still there after uninstall" } else { Pass 'the install folder is gone' }

if ($failed) { "`n$failed check(s) FAILED"; exit 1 }
"`nAll checks passed"
exit 0
