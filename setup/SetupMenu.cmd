<# : batch part (PowerShell reads this block as a comment)
@set "SETUPMENU_PS=powershell.exe"
@if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "SETUPMENU_PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
@set "SETUPMENU_FILE=%~f0"
@(goto) 2>nul & "%SETUPMENU_PS%" -NoProfile -ExecutionPolicy Bypass -Command "& ([scriptblock]::Create([IO.File]::ReadAllText($env:SETUPMENU_FILE))) %*"
#>
<#
.SYNOPSIS
    Menu-driven setup for TermWrap: status, install or repair, settings, uninstall.

.DESCRIPTION
    One file. Double-click SetupMenu.cmd for a numbered menu; it asks for administrator rights by
    itself. The same file is a PowerShell script, so it can also be run straight from the
    internet:   irm <address of SetupMenu.cmd> | iex

    Where the dlls come from:
      * the folder the file is in (an unpacked release, or the install folder), or -Source
      * otherwise the newest release is downloaded, checked against its SHA-256 and unpacked

    It installs what this Windows needs: the dlls for its architecture (x64, x86 or ARM64), and
    UmWrap and EndpWrap only on the editions that lack the features they add (Home and Server).

    Rules it follows:
      * Every install starts from stock. Install first removes whatever wrapper is there
        (RDP Wrapper, TermWrap, a half-finished install) and backs it up.
      * Fail to stock, never fail to dark. If Remote Desktop does not come back after the
        install, the script puts the stock Windows service back and restarts it.
      * It never turns Remote Desktop off by itself and leaves your settings alone
        (NLA, port, firewall rules, one-session-per-user).

    Restarting the Remote Desktop service disconnects every Remote Desktop session. Programs in
    those sessions keep running; people can reconnect after about half a minute.

.PARAMETER Action
    Menu (default) | Status | Install | Update | CheckUpdate | Uninstall | Settings.
    Clean is the old name of Uninstall.
    Status, Install, Update, CheckUpdate and Uninstall run without questions, for use from other
    scripts. Update fetches the newest release when it is newer than what is installed (or the
    release named by -Tag, whatever is installed) and lets that release's own SetupMenu.cmd install
    it, with the same parts as now. CheckUpdate only says what it found and changes nothing; its
    exit code is 2 when an update is available, 0 when not.
    "Newer" is decided by version for a build of a release. A development build has no place in
    the release numbering: for it the newest release is newer when that release was published
    after the build was made, and not otherwise.

.PARAMETER Source
    Folder with the dlls. Accepted names: TermWrap-x64.dll (as in a release), TermWrap.dll, or
    x64\TermWrap.dll; the same for UmWrap and EndpWrap, and for x86 and arm64.
    From cmd, put a path with spaces in single quotes: -Source 'C:\My Folder'

.PARAMETER Extras
    UmWrap (camera and USB redirection) and EndpWrap (audio recording redirection).
    Auto (default): on Home and Server editions. All: always. None: never.

.PARAMETER WithUmWrap
.PARAMETER WithEndpWrap
    Install that one whatever -Extras says.

.PARAMETER Tag
    Download this release instead of the newest one (for example a pre-release).

.PARAMETER ProductName
.PARAMETER InstallDir
.PARAMETER DataDir
    Override the names in the settings block below (used by the tests).

.EXAMPLE
    SetupMenu.cmd
.EXAMPLE
    SetupMenu.cmd -Action Install -Source C:\Downloads\TermWrap

.NOTES
    TermWrap is by llccd and contributors: https://github.com/llccd/TermWrap
    This script was contributed from TermServ Manager: https://github.com/iamromulan/TermServ-Manager
    Windows PowerShell 5.1, which every supported Windows has.
#>
[CmdletBinding()]
param(
    [ValidateSet('Menu', 'Status', 'Install', 'Update', 'CheckUpdate', 'Uninstall', 'Clean', 'Settings')]
    [string]$Action = 'Menu',
    [string]$Source,
    [ValidateSet('Auto', 'All', 'None')]
    [string]$Extras = 'Auto',
    [switch]$WithUmWrap,
    [switch]$WithEndpWrap,
    [string]$Tag,
    [string]$ProductName,
    [string]$InstallDir,
    [string]$DataDir
)

# ---------------------------------------------------------------------------------------------
# What this script installs. A project that ships TermWrap under its own name changes this
# block and nothing else.
# ---------------------------------------------------------------------------------------------
$Default = @{
    ProductName = 'TermServ Manager'
    InstallDir  = '%ProgramFiles%\TermServ-Manager'
    DataDir     = '%ProgramData%\TermServ-Manager'
    # "Install from the internet" downloads <ReleaseZip> and <ReleaseZip>.sha256 from this
    # repository's newest release on GitHub
    ReleaseRepo = 'iamromulan/TermServ-Manager'
    ReleaseZip  = 'TermServ-Manager.zip'
    # Filled in when a release is packaged. That copy of the script then downloads the release it
    # came with, so the script and the dlls always match. Empty: the newest release.
    ReleaseTag  = ''
    CreditLine  = 'https://github.com/iamromulan/TermServ-Manager - engine: TermWrap by llccd and contributors'
}
# ---------------------------------------------------------------------------------------------

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

if (-not $ProductName) { $ProductName = $Default.ProductName }
if (-not $InstallDir)  { $InstallDir = [Environment]::ExpandEnvironmentVariables($Default.InstallDir) }
if (-not $DataDir)     { $DataDir = [Environment]::ExpandEnvironmentVariables($Default.DataDir) }
$ReleaseRepo = $Default.ReleaseRepo
$ReleaseZip  = $Default.ReleaseZip
$ReleaseTag  = $Default.ReleaseTag
$AskedTag    = $Tag               # what -Tag said, before the script's own release is filled in
if (-not $Tag) { $Tag = $ReleaseTag }
$CreditLine  = $Default.CreditLine
$InstallDir  = $InstallDir.TrimEnd('\')
$InstallDll  = Join-Path $InstallDir 'TermWrap.dll'
$UmWrapDll   = Join-Path $InstallDir 'UmWrap.dll'
$Sys32       = Join-Path $env:SystemRoot 'System32'
$SysWow      = Join-Path $env:SystemRoot 'SysWOW64'
$Interactive = ($Action -eq 'Menu' -or $Action -eq 'Settings')
# The file this script was started from (set by the batch part). Empty when its text was piped
# to iex: then there is no file, and the dlls come from a release.
$ScriptFile  = $env:SETUPMENU_FILE
if ($ScriptFile -and -not (Test-Path -LiteralPath $ScriptFile)) { $ScriptFile = $null }
$ScriptDir   = if ($ScriptFile) { Split-Path $ScriptFile -Parent } else { $null }
$ScriptName  = 'SetupMenu.cmd'

# Changed while the script runs. A table, so the functions below can change it whatever scope
# they run in (the file is started as a script block, where $script: is not this scope).
$State = @{ Source = $Source; InstallOk = $false; ExitCode = 0; Leave = $false }

$Stock = @{
    TermService  = '%SystemRoot%\System32\termsrv.dll'
    UmRdpService = '%SystemRoot%\System32\umrdp.dll'
    Audio        = 'rdpendp.dll'
}
$TermSvcParams = 'HKLM:\SYSTEM\CurrentControlSet\Services\TermService\Parameters'
$UmRdpParams   = 'HKLM:\SYSTEM\CurrentControlSet\Services\UmRdpService\Parameters'
$TsKey         = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server'
$RdpTcp        = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp'
$TsPolicy      = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services'
$BuiltinFwRules = 'RemoteDesktop-UserMode-In-TCP', 'RemoteDesktop-UserMode-In-UDP'
# TermWrap reports what it patched to the Application event log under this source
$EventSource    = 'TermWrap'
$EventSourceKey = "HKLM:\SYSTEM\CurrentControlSet\Services\EventLog\Application\$EventSource"

# Folders and loose files that RDP Wrapper-style tools leave behind
$WrapperDirs  = @((Join-Path $env:ProgramFiles 'RDP Wrapper'), (Join-Path $env:ProgramFiles 'TermServ-Manager'),
                  (Join-Path $env:ProgramFiles 'TermServ Manager'), $InstallDir) | Select-Object -Unique
$WrapperFiles = @(
    (Join-Path $Sys32 'rdpwrap.dll'), (Join-Path $Sys32 'rdpwrap.ini'),
    (Join-Path $Sys32 'TermWrap.dll'), (Join-Path $Sys32 'UmWrap.dll'),
    (Join-Path $Sys32 'EndpWrap.dll'), (Join-Path $SysWow 'EndpWrap.dll')
)
$TaskPattern = 'rdpwrap|RDP Wrapper|autoupdate\.bat|RDPWInst|TermWrap'
$WrapperModules = '^(rdpwrap|TermWrap|UmWrap)\.dll$'

# ---------------------------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------------------------
function Write-Step([string]$m) { Write-Host "[*] $m" }
function Write-Ok([string]$m)   { Write-Host "[+] $m" -ForegroundColor Green }
function Write-Bad([string]$m)  { Write-Host "[!] $m" -ForegroundColor Yellow }

function Test-Admin {
    $p = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-RawValue([string]$Key, [string]$Name) {
    # Read without expanding %vars%, so we see exactly what is stored
    $k = Get-Item -LiteralPath $Key -ErrorAction SilentlyContinue
    if (-not $k) { return $null }
    return $k.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
}

function Set-HookValue([string]$Key, [string]$Name, [string]$Value, [string]$Type = 'ExpandString') {
    Set-ItemProperty -Path $Key -Name $Name -Value $Value -Type $Type
}

function Test-SamePath([string]$a, [string]$b) {
    if (-not $a -or -not $b) { return $false }
    return [Environment]::ExpandEnvironmentVariables($a).TrimEnd('\') -ieq [Environment]::ExpandEnvironmentVariables($b).TrimEnd('\')
}

function ConvertTo-RegPath([string]$Path) {
    # Store %ProgramFiles% instead of the literal folder, like the stock values do
    if ($Path.StartsWith($env:ProgramFiles, [StringComparison]::OrdinalIgnoreCase)) {
        return '%ProgramFiles%' + $Path.Substring($env:ProgramFiles.Length)
    }
    return $Path
}

function Remove-AtReboot([string]$Path) {
    # A dll that a running program still has loaded cannot be deleted now. It can be renamed,
    # which frees the name for a new install, and Windows deletes the renamed file at the next boot.
    try {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
        Initialize-Native
        $old = '{0}.{1}.old' -f $Path, [guid]::NewGuid().ToString('N').Substring(0, 8)
        Move-Item -LiteralPath $Path -Destination $old -Force
        return [TermWrapSetup.Native]::MoveFileExW($old, $null, 4)    # MOVEFILE_DELAY_UNTIL_REBOOT
    } catch { return $false }
}

function Get-TermServicePid {
    $svc = Get-CimInstance Win32_Service -Filter "Name='TermService'"
    if ($svc -and $svc.ProcessId) { return [int]$svc.ProcessId }
    return 0
}

function Get-LoadedWrappers([string]$ServiceName = 'TermService') {
    $svc = Get-CimInstance Win32_Service -Filter "Name='$ServiceName'"
    if (-not $svc -or -not $svc.ProcessId) { return @() }
    return @(Get-Process -Id $svc.ProcessId -Module -ErrorAction SilentlyContinue |
        Where-Object { $_.ModuleName -match $WrapperModules } | ForEach-Object { $_.FileName })
}

function Test-RdpEnabled {
    $v = Get-RawValue $TsPolicy 'fDenyTSConnections'
    if ($null -eq $v) { $v = Get-RawValue $TsKey 'fDenyTSConnections' }
    return ($v -eq 0)
}

function Get-RdpPort {
    $p = Get-RawValue $RdpTcp 'PortNumber'
    if (-not $p) { $p = 3389 }
    return [int]$p
}

function Test-Listener {
    # Locale-independent: is anything listening on the RDP port?
    return @(Get-NetTCPConnection -State Listen -LocalPort (Get-RdpPort) -ErrorAction SilentlyContinue).Count -gt 0
}

function Wait-Listener([int]$Seconds = 20) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    while (-not (Test-Listener)) {
        if ((Get-Date) -gt $deadline) { return $false }
        Start-Sleep -Milliseconds 500
    }
    return $true
}

function Test-InRdpSession {
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        return [System.Windows.Forms.SystemInformation]::TerminalServerSession
    } catch {
        return ($env:SESSIONNAME -like 'RDP-*')
    }
}

function Get-OtherSessionCount {
    # Other signed-in desktops (each has an explorer.exe). They get disconnected by a restart.
    $me = [Diagnostics.Process]::GetCurrentProcess().SessionId
    return @(Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -ne $me } |
        Select-Object -ExpandProperty SessionId -Unique).Count
}

function Get-Edition {
    $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $id = [string]$cv.EditionID
    [pscustomobject]@{
        # The registry ProductName still says "Windows 10" on Windows 11; the WMI caption is right
        Name        = ([string](Get-CimInstance Win32_OperatingSystem).Caption).Replace('Microsoft ', '').Trim()
        EditionId   = $id
        # UmWrap and EndpWrap are only needed where Windows leaves out camera/USB and audio
        # recording redirection: the Home ("Core...") and Server editions
        NeedsExtras = ($id -like 'Core*' -or $id -like 'Server*')
    }
}

function Get-Engine([string]$ServiceDll) {
    if (Test-SamePath $ServiceDll $Stock.TermService) { return 'stock Windows (no wrapper)' }
    if (Test-SamePath $ServiceDll $InstallDll) {
        if ($ProductName -eq 'TermWrap') { return 'TermWrap' }
        return "$ProductName (TermWrap)"
    }
    if ($ServiceDll -match 'TermWrap\.dll') { return "TermWrap, installed somewhere else ($ServiceDll)" }
    if ($ServiceDll -match 'rdpwrap') { return 'RDP Wrapper' }
    return "UNKNOWN wrapper ($ServiceDll)"
}

function Register-EventSource {
    # The report is plain text. Windows' own EventCreate.exe is a message file that shows such
    # text as it is, so Event Viewer displays it without a "description cannot be found" notice.
    New-Item -Path $EventSourceKey -Force | Out-Null
    Set-ItemProperty -Path $EventSourceKey -Name EventMessageFile -Value '%SystemRoot%\System32\EventCreate.exe' -Type ExpandString
    Set-ItemProperty -Path $EventSourceKey -Name TypesSupported -Value 7 -Type DWord
}

function Unregister-EventSource {
    if (Test-Path -LiteralPath $EventSourceKey) { Remove-Item -LiteralPath $EventSourceKey -Recurse -Force }
}

function Get-LastReport {
    # The newest report TermWrap wrote: 1 = all patches applied, 2 = some missing, 3 = the search faulted
    # (UmWrap and EndpWrap write to the same source with other IDs)
    $e = Get-WinEvent -LogName Application -FilterXPath "*[System[Provider[@Name='$EventSource'] and (EventID=1 or EventID=2 or EventID=3)]]" -MaxEvents 1 -ErrorAction SilentlyContinue
    if (-not $e) { return $null }
    $text = if ($e.Properties.Count) { [string]$e.Properties[0].Value } else { '' }
    $started = $null
    $tsPid = Get-TermServicePid
    if ($tsPid) { $started = (Get-Process -Id $tsPid -ErrorAction SilentlyContinue).StartTime }
    [pscustomobject]@{
        Time    = $e.TimeCreated
        Id      = $e.Id
        Text    = $text
        Summary = (($text -split "`r?`n")[0] -replace '^termsrv\.dll \S+: ', '')
        # The engine writes its report as the service starts. Anything else (a report from an earlier
        # start, or one written by a test tool) does not describe the running service.
        Current = ($started -and $e.TimeCreated -ge $started.AddSeconds(-5) -and $e.TimeCreated -le $started.AddMinutes(2))
    }
}

function Get-UmWrapReport {
    # The newest report UmWrap wrote: 11 = both changes made, 12 = one missing, 13 = the search faulted
    $e = Get-WinEvent -LogName Application -FilterXPath "*[System[Provider[@Name='$EventSource'] and (EventID=11 or EventID=12 or EventID=13)]]" -MaxEvents 1 -ErrorAction SilentlyContinue
    if (-not $e) { return $null }
    $text = if ($e.Properties.Count) { [string]$e.Properties[0].Value } else { '' }
    $started = $null
    $svc = Get-CimInstance Win32_Service -Filter "Name='UmRdpService'"
    if ($svc -and $svc.ProcessId) { $started = (Get-Process -Id $svc.ProcessId -ErrorAction SilentlyContinue).StartTime }
    [pscustomobject]@{
        Time    = $e.TimeCreated
        Id      = $e.Id
        Text    = $text
        Summary = (($text -split "`r?`n")[0] -replace '^umrdp\.dll \S+: ', '')
        # UmRdpService may share its process with other services, which then started earlier
        Current = ($started -and $e.TimeCreated -ge $started.AddSeconds(-5))
    }
}

function Show-LastReport([switch]$Full) {
    $r = Get-LastReport
    if (-not $r -or -not $r.Current) { return }
    $line = "  Engine report  : $($r.Summary)"
    if ($r.Id -eq 1) { Write-Host $line } else { Write-Host $line -ForegroundColor Yellow }
    if ($Full -or $r.Id -ne 1) { ($r.Text -split "`r?`n") | Select-Object -Skip 1 | ForEach-Object { Write-Host "                   $_" } }
}

function Get-WrapperTasks {
    @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object {
        $t = $_
        ($t.TaskName -match $TaskPattern) -or
        @($t.Actions | Where-Object { ($_.PSObject.Properties['Execute'] -and $_.Execute -match $TaskPattern) -or
                                      ($_.PSObject.Properties['Arguments'] -and $_.Arguments -match $TaskPattern) }).Count -gt 0
    })
}

function Get-RdpwinstFirewallRules {
    # RDPWInst adds two rules literally named "Remote Desktop" (TCP + UDP 3389, profile any).
    # Windows' own rules are "Remote Desktop - User Mode (...)", so the exact name is a safe match.
    @(Get-NetFirewallRule -DisplayName 'Remote Desktop' -ErrorAction SilentlyContinue)
}

function Get-State {
    $termsrv = Join-Path $Sys32 'termsrv.dll'
    $sig = Get-AuthenticodeSignature -FilePath $termsrv
    [pscustomobject]@{
        TermServiceDll  = Get-RawValue $TermSvcParams 'ServiceDll'
        UmRdpServiceDll = Get-RawValue $UmRdpParams 'ServiceDll'
        AudioEnumerator = Get-RawValue $RdpTcp 'AudioEnumeratorDll'
        TermsrvVersion  = (Get-Item $termsrv).VersionInfo.FileVersionRaw.ToString()
        TermsrvSigned   = $sig.Status.ToString()
        Dirs            = @($WrapperDirs | Where-Object { Test-Path -LiteralPath $_ })
        Files           = @($WrapperFiles | Where-Object { Test-Path -LiteralPath $_ })
        Tasks           = @(Get-WrapperTasks)
        FirewallRules   = @(Get-RdpwinstFirewallRules)
        RdpEnabled      = Test-RdpEnabled
    }
}

# ---------------------------------------------------------------------------------------------
# Status
# ---------------------------------------------------------------------------------------------
function Show-Summary {
    $dll = Get-RawValue $TermSvcParams 'ServiceDll'
    $svc = Get-Service TermService
    $rdp = Test-RdpEnabled
    $listen = Test-Listener
    Write-Host ("  Engine         : {0}" -f (Get-Engine $dll))
    $ver = Get-InstalledVersion
    if ($ver) { Write-Host ("  Version        : {0}" -f (Format-Version $ver)) }
    $line = "  Remote Desktop : {0}, service {1}, {2}" -f $(if ($rdp) { 'on' } else { 'OFF' }), $svc.Status.ToString().ToLower(),
        $(if ($listen) { "listening on port $(Get-RdpPort)" } else { 'NOT listening' })
    if ($rdp -and -not $listen) { Write-Host $line -ForegroundColor Yellow } else { Write-Host $line }
    Show-LastReport
    $extras = @()
    if ((Get-RawValue $UmRdpParams 'ServiceDll') -match 'UmWrap\.dll') { $extras += 'UmWrap (camera, USB)' }
    if ((Get-RawValue $RdpTcp 'AudioEnumeratorDll') -ieq 'EndpWrap.dll') { $extras += 'EndpWrap (audio recording)' }
    if ($extras.Count) { Write-Host "  Also installed : $($extras -join ', ')" }
    $on = @($Settings | ForEach-Object { '{0} {1}' -f $_.Short, $(if ((Get-SettingState $_).IsOn) { 'ON' } else { 'OFF' }) })
    Write-Host "  Settings       : $($on -join ', ')"
}

function Show-Status {
    $s = Get-State
    $ed = Get-Edition
    $svc = Get-CimInstance Win32_Service -Filter "Name='TermService'"
    $loaded = @(Get-LoadedWrappers 'TermService') + @(Get-LoadedWrappers 'UmRdpService')
    Write-Host ''
    Write-Host ("Windows          : {0} ({1})" -f $ed.Name, $ed.EditionId)
    Write-Host ("Engine           : {0}" -f (Get-Engine $s.TermServiceDll))
    $ver = Get-InstalledVersion
    if ($ver) { Write-Host ("Version          : {0} (commit {1})" -f (Format-Version $ver), $ver.Commit) }
    if ($ReleaseTag) { Write-Host ("This setup file  : {0}" -f $ReleaseTag) }
    Write-Host ("TermService      : {0} (PID {1}), ServiceDll = {2}" -f $svc.State, $svc.ProcessId, $s.TermServiceDll)
    Write-Host ("Loaded wrapper   : {0}" -f $(if ($loaded.Count) { $loaded -join '; ' } else { 'none' }))
    $rep = Get-LastReport
    if ($rep -and $rep.Current) {
        Write-Host ("Engine report    : {0} ({1:HH:mm:ss})" -f $rep.Summary, $rep.Time)
        ($rep.Text -split "`r?`n") | Select-Object -Skip 1 | ForEach-Object { Write-Host "                   $_" }
    } elseif ($loaded.Count) {
        Write-Host 'Engine report    : none for this start (older TermWrap builds do not write one)'
    }
    Write-Host ("UmRdpService     : ServiceDll = {0}" -f $s.UmRdpServiceDll)
    if ($s.UmRdpServiceDll -match 'UmWrap\.dll') {
        $um = Get-UmWrapReport
        if ($um -and $um.Current) {
            Write-Host ("UmWrap report    : {0} ({1:HH:mm:ss})" -f $um.Summary, $um.Time)
            ($um.Text -split "`r?`n") | Select-Object -Skip 1 | ForEach-Object { Write-Host "                   $_" }
        } else {
            Write-Host 'UmWrap report    : none yet (UmRdpService writes it when it starts)'
        }
    }
    Write-Host ("AudioEnumerator  : {0}" -f $s.AudioEnumerator)
    if ($s.AudioEnumerator -ieq 'EndpWrap.dll') {
        $dirs = @($Sys32); if ([Environment]::Is64BitOperatingSystem) { $dirs += $SysWow }
        $missing = @($dirs | Where-Object { -not (Test-Path -LiteralPath (Join-Path $_ 'EndpWrap.dll')) })
        if ($missing.Count) { Write-Bad "EndpWrap.dll is missing in $($missing -join ', '): programs loaded from there get no remote audio. Run Install / repair, or Uninstall." }
    }
    Write-Host ("termsrv.dll      : {0}, signature {1}" -f $s.TermsrvVersion, $s.TermsrvSigned)
    Write-Host ("Remote Desktop   : {0}; port {1} {2}" -f $(if ($s.RdpEnabled) { 'on' } else { 'OFF' }), (Get-RdpPort), $(if (Test-Listener) { 'listening' } else { 'NOT listening' }))
    Write-Host ("Other sessions   : {0} signed in" -f (Get-OtherSessionCount))
    Write-Host ("Wrapper folders  : {0}" -f $(if ($s.Dirs.Count) { $s.Dirs -join '; ' } else { 'none' }))
    Write-Host ("Loose files      : {0}" -f $(if ($s.Files.Count) { $s.Files -join '; ' } else { 'none' }))
    Write-Host ("Scheduled tasks  : {0}" -f $(if ($s.Tasks.Count) { ($s.Tasks | ForEach-Object { $_.TaskPath + $_.TaskName }) -join '; ' } else { 'none' }))
    Write-Host ("RDPWInst fw rules: {0}" -f $s.FirewallRules.Count)
    Write-Host ''
}

# ---------------------------------------------------------------------------------------------
# Service restart
# ---------------------------------------------------------------------------------------------
function Confirm-Restart([string]$What) {
    # Only the menu asks; -Action Install / Uninstall run without questions.
    if (-not $Interactive) { return $true }
    Write-Host ''
    Write-Bad "$What restarts the Remote Desktop service."
    $others = Get-OtherSessionCount
    if ($others) { Write-Bad "$others other signed-in session(s) will be disconnected. Their programs keep running." }
    if (Test-InRdpSession) {
        Write-Bad 'You are connected over Remote Desktop: your own session will be disconnected too.'
        Write-Bad 'The script keeps running. Reconnect after about 30 seconds and check the status.'
    }
    return (Read-Yes 'Type YES to continue')
}

function Read-Yes([string]$Prompt) {
    # The whole word, in any case. Anything else is a no, and the answer is repeated so that a
    # typing mistake is not taken for a decision.
    $a = ([string](Read-Host $Prompt)).Trim()
    if ($a -ieq 'YES') { return $true }
    Write-Host "The answer was '$a', not YES."
    return $false
}

function Restart-TermService {
    Write-Step 'Restarting the Remote Desktop service (TermService)...'
    $svc = Get-CimInstance Win32_Service -Filter "Name='TermService'"
    $oldPid = 0
    if ($svc.ProcessId) {
        $oldPid = [int]$svc.ProcessId
        $shared = @(Get-CimInstance Win32_Service -Filter "ProcessId=$oldPid" | Where-Object { $_.Name -ne 'TermService' })
        if ($shared.Count) { throw "TermService shares its process with: $($shared.Name -join ', '). Reboot instead." }
        # TermService usually refuses a normal stop, so end its dedicated svchost (what RDPWInst does too)
        Stop-Process -Id $oldPid -Force
        $deadline = (Get-Date).AddSeconds(30)
        while ($true) {
            # Done when it is stopped, or when Windows already started it again by itself
            if ((Get-Service TermService).Status -eq 'Stopped') { break }
            $now = Get-TermServicePid
            if ($now -and $now -ne $oldPid) { break }
            if ((Get-Date) -gt $deadline) { throw 'TermService did not stop within 30 seconds.' }
            Start-Sleep -Milliseconds 500
        }
    }
    if ((Get-Service TermService).Status -ne 'Running') { Start-Service TermService }
    (Get-Service TermService).WaitForStatus('Running', [TimeSpan]::FromSeconds(30))
    $um = Get-Service UmRdpService -ErrorAction SilentlyContinue
    if ($um -and $um.Status -ne 'Running') { Start-Service UmRdpService -ErrorAction SilentlyContinue }
    Write-Ok 'TermService is running.'
}

function Restart-UmRdpService {
    try {
        Restart-Service UmRdpService -Force
    } catch {
        Write-Bad "Could not restart UmRdpService: $($_.Exception.Message) A reboot will finish the change."
    }
}

# ---------------------------------------------------------------------------------------------
# Clean (back to stock)
# ---------------------------------------------------------------------------------------------
function Invoke-Clean {
    $s = Get-State
    $termHooked = -not (Test-SamePath $s.TermServiceDll $Stock.TermService)
    $umHooked   = -not (Test-SamePath $s.UmRdpServiceDll $Stock.UmRdpService)
    $audioHooked = ($s.AudioEnumerator -and $s.AudioEnumerator -ine $Stock.Audio)
    $loaded = @(Get-LoadedWrappers 'TermService')
    $hasSource = Test-Path -LiteralPath $EventSourceKey
    $dirty = $termHooked -or $umHooked -or $audioHooked -or $loaded.Count -or $s.Dirs.Count -or $s.Files.Count -or
             $s.Tasks.Count -or $s.FirewallRules.Count -or ($s.TermsrvSigned -ne 'Valid') -or $hasSource
    if (-not $dirty) {
        Write-Ok 'Already stock: nothing to remove.'
        return
    }

    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backup = Join-Path $DataDir "backups\$stamp"
    New-Item -ItemType Directory -Force -Path $backup | Out-Null
    Write-Step "Backing up the current state to $backup"
    & reg.exe export 'HKLM\SYSTEM\CurrentControlSet\Services\TermService' (Join-Path $backup 'TermService.reg') /y | Out-Null
    & reg.exe export 'HKLM\SYSTEM\CurrentControlSet\Services\UmRdpService' (Join-Path $backup 'UmRdpService.reg') /y | Out-Null
    & reg.exe export 'HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server' (Join-Path $backup 'Terminal Server.reg') /y | Out-Null
    foreach ($d in $s.Dirs)  { Copy-Item -LiteralPath $d -Destination (Join-Path $backup (Split-Path $d -Leaf)) -Recurse -Force }
    foreach ($f in $s.Files) { Copy-Item -LiteralPath $f -Destination (Join-Path $backup ((Split-Path (Split-Path $f) -Leaf) + '_' + (Split-Path $f -Leaf))) -Force }
    foreach ($t in $s.Tasks) { Export-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath | Out-File -Encoding unicode (Join-Path $backup ("task_" + ($t.TaskName -replace '[^\w.-]', '_') + '.xml')) }

    Write-Step 'Resetting the service hooks to stock...'
    if ($termHooked) {
        Set-HookValue $TermSvcParams 'ServiceDll' $Stock.TermService
        Write-Ok "TermService ServiceDll: '$($s.TermServiceDll)' -> stock"
    }
    if ($umHooked) {
        Set-HookValue $UmRdpParams 'ServiceDll' $Stock.UmRdpService
        Write-Ok "UmRdpService ServiceDll: '$($s.UmRdpServiceDll)' -> stock"
    }
    if ($audioHooked) {
        Set-HookValue $RdpTcp 'AudioEnumeratorDll' $Stock.Audio 'String'
        Write-Ok "AudioEnumeratorDll: '$($s.AudioEnumerator)' -> stock"
    }

    foreach ($t in $s.Tasks) {
        Unregister-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath -Confirm:$false
        Write-Ok "Removed scheduled task $($t.TaskPath)$($t.TaskName)"
    }

    # A wrapper DLL stays loaded until its service restarts, so restart before deleting files.
    # Skip the restart (and the dropped sessions) when no wrapper is loaded.
    if ($termHooked -or $loaded.Count -or (Get-Service TermService).Status -ne 'Running') { Restart-TermService }
    if ($umHooked) { Restart-UmRdpService }

    if ($hasSource) {
        Unregister-EventSource
        Write-Ok "Removed the '$EventSource' event log source"
    }

    foreach ($p in @($s.Dirs) + @($s.Files)) {
        try {
            Remove-Item -LiteralPath $p -Recurse -Force
            Write-Ok "Removed $p"
        } catch {
            if (Remove-AtReboot $p) { Write-Ok "$p is in use by a running program; Windows removes it at the next restart" }
            else { Write-Bad "Could not remove $p (still in use?). Delete it after the next reboot." }
        }
    }
    # EndpWrap needs Zydis.dll next to it in System32/SysWOW64; remove it only if EndpWrap was there
    foreach ($dir in @($Sys32, $SysWow)) {
        $z = Join-Path $dir 'Zydis.dll'
        if ($s.Files -contains (Join-Path $dir 'EndpWrap.dll') -and (Test-Path -LiteralPath $z)) {
            try {
                Copy-Item -LiteralPath $z -Destination (Join-Path $backup ((Split-Path $dir -Leaf) + '_Zydis.dll')) -Force
                Remove-Item -LiteralPath $z -Force
                Write-Ok "Removed $z"
            } catch {
                Write-Bad "Could not remove $z (still in use?). Delete it after the next reboot."
            }
        }
    }

    if ($s.FirewallRules.Count) {
        if ($s.RdpEnabled) {
            Get-NetFirewallRule -Name $BuiltinFwRules -ErrorAction SilentlyContinue | Where-Object { $_.Enabled -ne 'True' } | Enable-NetFirewallRule
        }
        $builtinOk = @(Get-NetFirewallRule -Name $BuiltinFwRules -ErrorAction SilentlyContinue | Where-Object { $_.Enabled -eq 'True' }).Count -eq 2
        if ($builtinOk -or -not $s.RdpEnabled) {
            $s.FirewallRules | Remove-NetFirewallRule
            Write-Ok "Removed $($s.FirewallRules.Count) RDPWInst 'Remote Desktop' firewall rule(s); Windows' built-in rules are in place"
        } else {
            Write-Bad "Kept RDPWInst's 'Remote Desktop' firewall rules: Windows' built-in rules are missing or disabled"
        }
    }

    if ($s.TermsrvSigned -ne 'Valid') {
        Write-Bad "termsrv.dll signature is '$($s.TermsrvSigned)': it may be patched on disk. Running SFC to restore it..."
        & "$Sys32\sfc.exe" /scanfile="$Sys32\termsrv.dll" | Out-Host
        $after = (Get-AuthenticodeSignature -FilePath (Join-Path $Sys32 'termsrv.dll')).Status
        if ($after -eq 'Valid') { Write-Ok 'termsrv.dll restored; reboot to load it.' }
        else { Write-Bad "termsrv.dll is still '$after'. Run DISM /Online /Cleanup-Image /RestoreHealth, then SFC again." }
    }

    Write-Ok "Back to stock. Backup: $backup"
}

# ---------------------------------------------------------------------------------------------
# Finding the files
# ---------------------------------------------------------------------------------------------
$MachineOf = @{ x64 = 0x8664; x86 = 0x014C; arm64 = 0xAA64 }

function Get-OsArch {
    # The architecture of Windows itself, whatever kind of process this is
    if (-not [Environment]::Is64BitOperatingSystem) { return 'x86' }
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    if ($cpu -and [int]$cpu.Architecture -eq 12) { return 'arm64' }
    return 'x64'
}

function Get-PeMachine([string]$Path) {
    $b = [IO.File]::ReadAllBytes($Path)
    if ($b.Length -lt 0x40 -or $b[0] -ne 0x4D -or $b[1] -ne 0x5A) { return 0 }
    $pe = [BitConverter]::ToInt32($b, 0x3C)
    if ($pe -lt 0 -or $pe + 6 -gt $b.Length) { return 0 }
    return [int][BitConverter]::ToUInt16($b, $pe + 4)
}

function Test-NeedsZydis([string]$Path) {
    # Builds that link Zydis statically do not import Zydis.dll
    $text = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($Path))
    return $text.IndexOf('Zydis.dll', [StringComparison]::OrdinalIgnoreCase) -ge 0
}

function Initialize-Native {
    if (-not ('TermWrapSetup.Native' -as [type])) {
        Add-Type -Namespace TermWrapSetup -Name Native -MemberDefinition @'
[DllImport("kernel32", SetLastError = true, CharSet = CharSet.Unicode)] public static extern IntPtr LoadLibraryW(string path);
[DllImport("kernel32")] public static extern bool FreeLibrary(IntPtr h);
[DllImport("kernel32", SetLastError = true, CharSet = CharSet.Unicode)] public static extern bool MoveFileExW(string from, string to, int flags);
'@
    }
}

function Test-LoadLibrary([string]$Path) {
    # Loading one of these dlls here is safe: Zydis.dll is a plain library, and EndpWrap.dll only
    # patches the copy of rdpendp.dll in this process. It fails when something the dll needs
    # (the Visual C++ runtime) is missing, which would also stop the program that loads it later.
    Initialize-Native
    $h = [TermWrapSetup.Native]::LoadLibraryW($Path)
    if ($h -eq [IntPtr]::Zero) { return $false }
    [void][TermWrapSetup.Native]::FreeLibrary($h)
    return $true
}

function Find-File([string]$Dir, [string]$Wrapper, [string]$Arch) {
    # The names a release uses (TermWrap-x64.dll), a plain name when the file is for this
    # architecture (TermWrap.dll), or a folder per architecture (x64\TermWrap.dll)
    $want = $MachineOf[$Arch]
    foreach ($p in @((Join-Path $Dir "$Wrapper-$Arch.dll"), (Join-Path $Dir "$Wrapper.dll"), (Join-Path (Join-Path $Dir $Arch) "$Wrapper.dll"))) {
        if ((Test-Path -LiteralPath $p -PathType Leaf) -and (Get-PeMachine $p) -eq $want) { return $p }
    }
    return $null
}

function Get-SourceDirs([string]$Arch) {
    if ($State.Source) { return @($State.Source) }
    if (-not $ScriptDir) { return @() }
    $dirs = @($ScriptDir)
    # In the repository the script is in setup\: use the build output, the static build first
    # (msbuild /p:StaticZydis=true, nothing else to install)
    $repo = Split-Path $ScriptDir -Parent
    if ($repo -and (Test-Path -LiteralPath (Join-Path $repo 'TermWrap.sln'))) {
        $out = switch ($Arch) { 'x64' { @('x64') } 'arm64' { @('ARM64', 'ARM64EC') } default { @('') } }
        foreach ($o in $out) {
            foreach ($c in 'ReleaseStatic', 'Release') { $dirs += (Join-Path (Join-Path $repo $o) $c).TrimEnd('\') }
        }
    }
    return $dirs
}

function Find-Source {
    # What there is to install for this Windows, or $null when there is no TermWrap dll for it
    $arch = Get-OsArch
    $dirs = @(Get-SourceDirs $arch | Where-Object { $_ -and (Test-Path -LiteralPath $_) })
    $src = [pscustomobject]@{ Arch = $arch; Dir = $null; TermWrap = $null; Zydis = $null; UmWrap = $null; EndpWrap = $null; EndpWrap32 = $null; Script = $null }
    foreach ($d in $dirs) {
        $src.TermWrap = Find-File $d 'TermWrap' $arch
        if ($src.TermWrap) { $src.Dir = $d; break }
    }
    if (-not $src.TermWrap) { return $null }

    # A default (not static) build needs Zydis.dll: next to the dll, or in the repository's Zydis output
    $zydis = @(Join-Path (Split-Path $src.TermWrap -Parent) 'Zydis.dll')
    if ($ScriptDir -and -not $State.Source) { $zydis += Join-Path (Split-Path $ScriptDir -Parent) $(if ($arch -eq 'x86') { 'zydis\msvc\bin\ReleaseX86\Zydis.dll' } else { 'zydis\msvc\bin\ReleaseX64\Zydis.dll' }) }
    $src.Zydis = $zydis | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1

    foreach ($d in $dirs) {
        if (-not $src.UmWrap) { $src.UmWrap = Find-File $d 'UmWrap' $arch }
        if (-not $src.EndpWrap) { $src.EndpWrap = Find-File $d 'EndpWrap' $arch }
    }
    # 32-bit programs on 64-bit Windows load the 32-bit EndpWrap
    if ($arch -ne 'x86') {
        foreach ($d in @($dirs) + @(Get-SourceDirs 'x86' | Where-Object { $_ -and (Test-Path -LiteralPath $_) })) {
            if (-not $src.EndpWrap32) { $src.EndpWrap32 = Find-File $d 'EndpWrap' 'x86' }
        }
    }
    $script = Join-Path $src.Dir $ScriptName
    $src.Script = if (Test-Path -LiteralPath $script -PathType Leaf) { $script } else { $ScriptFile }
    return $src
}

function Get-Release([string]$Release = $Tag) {
    # Download the release zip, check it against its published SHA-256, unpack it. Returns the folder.
    # No release named: the newest one.
    $base = if ($Release) { "https://github.com/$ReleaseRepo/releases/download/$Release" } else { "https://github.com/$ReleaseRepo/releases/latest/download" }
    $dir = Join-Path $env:TEMP ('setupmenu-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $zip = Join-Path $dir $ReleaseZip
    Write-Step "Downloading $base/$ReleaseZip"
    $oldProgress = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri "$base/$ReleaseZip" -OutFile $zip -UseBasicParsing
        $sum = (Invoke-WebRequest -Uri "$base/$ReleaseZip.sha256" -UseBasicParsing).Content
    } catch {
        throw "Could not download $ReleaseZip from $base ($($_.Exception.Message)). Download the zip yourself, unpack it and run $ScriptName from that folder."
    } finally {
        $ProgressPreference = $oldProgress
    }
    if ($sum -is [byte[]]) { $sum = [Text.Encoding]::ASCII.GetString($sum) }
    $want = (([string]$sum).Trim() -split '\s+')[0]
    $got = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
    if ($want -notmatch '^[0-9A-Fa-f]{64}$' -or $got -ine $want) {
        throw "The downloaded $ReleaseZip does not match its published SHA-256 (got $got). Nothing was installed."
    }
    Write-Ok "Downloaded, SHA-256 matches ($got)"
    $out = Join-Path $dir 'files'
    Expand-Archive -LiteralPath $zip -DestinationPath $out -Force
    return $out
}

function Get-SourceOrRelease {
    # The files next to the script (or in -Source); otherwise a release from the internet
    $src = Find-Source
    if ($src) { return $src }
    $arch = Get-OsArch
    if ($State.Source) {
        $other = @(Get-ChildItem -LiteralPath $State.Source -Filter 'TermWrap*.dll' -File -ErrorAction SilentlyContinue | ForEach-Object {
            $m = Get-PeMachine $_.FullName
            $name = $MachineOf.Keys | Where-Object { $MachineOf[$_] -eq $m } | Select-Object -First 1
            "$($_.Name) is a $(if ($name) { $name } else { '0x{0:X4}' -f $m }) build"
        })
        if ($other.Count) { throw "No TermWrap dll for this Windows ($arch) in $($State.Source): $($other -join '; ')." }
        throw "TermWrap dll not found in $($State.Source). It needs TermWrap-$arch.dll or TermWrap.dll."
    }
    $State.Source = Get-Release
    $src = Find-Source
    if (-not $src) { throw "The release has no TermWrap dll for this Windows ($arch)." }
    return $src
}

# ---------------------------------------------------------------------------------------------
# Install
# ---------------------------------------------------------------------------------------------
function Get-Plan($Src) {
    # Which of UmWrap and EndpWrap to install. They add camera/USB and audio recording
    # redirection to the editions that lack them; elsewhere they are not needed.
    $ed = Get-Edition
    $auto = ($Extras -eq 'Auto' -and $ed.NeedsExtras)
    $wantUm = [bool]$WithUmWrap -or $Extras -eq 'All' -or $auto
    $wantEndp = [bool]$WithEndpWrap -or $Extras -eq 'All' -or $auto
    $notes = @()

    $um = $false
    if ($wantUm) {
        if ($Src.UmWrap) { $um = $true }
        elseif ($WithUmWrap -or $Extras -eq 'All') { throw "UmWrap was asked for, but there is no UmWrap dll for $($Src.Arch) in $($Src.Dir)." }
        else { $notes += "UmWrap (camera and USB redirection) is not installed: no UmWrap dll for $($Src.Arch) here." }
    }

    $endp = $false
    if ($wantEndp) {
        # Every program that uses remote audio loads EndpWrap, so it is only installed when it can
        # be loaded everywhere: with nothing else to install, and with the 32-bit one beside it
        $problem = $null
        if (-not $Src.EndpWrap) { $problem = "no EndpWrap dll for $($Src.Arch) here" }
        elseif (Test-NeedsZydis $Src.EndpWrap) { $problem = 'this EndpWrap needs Zydis.dll in the system folder; use the static build' }
        elseif ($Src.Arch -ne 'x86' -and -not $Src.EndpWrap32) { $problem = 'the 32-bit EndpWrap dll, which 32-bit programs load, is not here' }
        elseif ($Src.EndpWrap32 -and (Test-NeedsZydis $Src.EndpWrap32)) { $problem = 'the 32-bit EndpWrap needs Zydis.dll; use the static build' }
        if (-not $problem) { $endp = $true }
        elseif ($WithEndpWrap -or $Extras -eq 'All') { throw "EndpWrap was asked for, but $problem." }
        else { $notes += "EndpWrap (audio recording redirection) is not installed: $problem." }
    }
    [pscustomobject]@{ UmWrap = $um; EndpWrap = $endp; Notes = $notes; Edition = $ed }
}

function Test-Source($Src) {
    # Everything that can be checked before touching the system
    if (Test-NeedsZydis $Src.TermWrap) {
        if (-not $Src.Zydis) { throw "This TermWrap dll needs Zydis.dll, and it is not in $($Src.Dir)." }
        if (-not (Test-LoadLibrary $Src.Zydis)) {
            throw 'Zydis.dll cannot be loaded. Install the Visual C++ v14 Redistributable first: https://learn.microsoft.com/cpp/windows/latest-supported-vc-redist'
        }
    }
}

function Copy-Staged($Src, $Plan, [string]$Stage) {
    # A private copy under the names the files are installed with
    New-Item -ItemType Directory -Force -Path $Stage | Out-Null
    Copy-Item -LiteralPath $Src.TermWrap -Destination (Join-Path $Stage 'TermWrap.dll') -Force
    if ($Src.Zydis -and (Test-NeedsZydis $Src.TermWrap)) { Copy-Item -LiteralPath $Src.Zydis -Destination (Join-Path $Stage 'Zydis.dll') -Force }
    if ($Plan.UmWrap) { Copy-Item -LiteralPath $Src.UmWrap -Destination (Join-Path $Stage 'UmWrap.dll') -Force }
    if ($Plan.EndpWrap) {
        Copy-Item -LiteralPath $Src.EndpWrap -Destination (Join-Path $Stage 'EndpWrap.dll') -Force
        if ($Src.EndpWrap32) { Copy-Item -LiteralPath $Src.EndpWrap32 -Destination (Join-Path $Stage 'EndpWrap32.dll') -Force }
    }
    if ($Src.Script) { Copy-Item -LiteralPath $Src.Script -Destination (Join-Path $Stage $ScriptName) -Force }
}

function Get-InstallProblem {
    # $null when the new engine is really running, otherwise what is wrong
    if (-not @(Get-LoadedWrappers 'TermService' | Where-Object { $_ -match 'TermWrap\.dll$' }).Count) {
        return 'TermWrap.dll is not loaded in TermService.'
    }
    if ((Test-RdpEnabled) -and -not (Wait-Listener 20)) {
        return "Nothing is listening on the Remote Desktop port ($(Get-RdpPort))."
    }
    return $null
}

function Restore-Stock {
    # Fail to stock, never fail to dark
    Write-Step 'Putting Remote Desktop back to stock...'
    try {
        Set-HookValue $TermSvcParams 'ServiceDll' $Stock.TermService
        Set-HookValue $UmRdpParams 'ServiceDll' $Stock.UmRdpService
        Set-HookValue $RdpTcp 'AudioEnumeratorDll' $Stock.Audio 'String'
        Restart-TermService
        Write-Ok 'Back to stock. Remote Desktop works as it does without a wrapper (one session at a time).'
        return $true
    } catch {
        Write-Bad "Could not restart TermService: $($_.Exception.Message)"
        Write-Bad 'The registry is back to stock. Reboot to get Remote Desktop back.'
        return $false
    }
}

function Install-EndpWrap([string]$Stage) {
    # Returns $true when EndpWrap is in place and Windows was told to use it
    # (the leading comma keeps the pair together: without it PowerShell flattens the one-item list)
    $pairs = @(, @((Join-Path $Stage 'EndpWrap.dll'), (Join-Path $Sys32 'EndpWrap.dll')))
    $staged32 = Join-Path $Stage 'EndpWrap32.dll'
    if (Test-Path -LiteralPath $staged32) { $pairs += , @($staged32, (Join-Path $SysWow 'EndpWrap.dll')) }
    try {
        foreach ($p in $pairs) { Copy-Item -LiteralPath $p[0] -Destination $p[1] -Force }
        # Only point Windows at it when it loads: a dll that does not load would leave every
        # program without remote audio
        if (-not (Test-LoadLibrary (Join-Path $Sys32 'EndpWrap.dll'))) { throw 'EndpWrap.dll did not load.' }
        Set-HookValue $RdpTcp 'AudioEnumeratorDll' 'EndpWrap.dll' 'String'
        return $true
    } catch {
        Write-Bad "EndpWrap was not installed: $($_.Exception.Message) Audio recording redirection stays as Windows has it."
        Set-HookValue $RdpTcp 'AudioEnumeratorDll' $Stock.Audio 'String'
        foreach ($p in $pairs) { Remove-Item -LiteralPath $p[1] -Force -ErrorAction SilentlyContinue }
        return $false
    }
}

function Invoke-Install {
    $src = Get-SourceOrRelease
    $plan = Get-Plan $src
    Test-Source $src
    $new = Get-DllVersion $src.TermWrap
    Write-Step "Installing $(if ($new -and $new.Tag) { "$(Format-Version $new) " })from $($src.Dir) ($($src.Arch))"
    foreach ($n in $plan.Notes) { Write-Bad $n }

    # Work from a private copy: the source may sit inside a folder that Clean removes
    $stage = Join-Path $env:TEMP ('termwrap-setup-' + [guid]::NewGuid().ToString('N'))
    Copy-Staged $src $plan $stage

    $State.InstallOk = $false
    $ok = $false
    try {
        Invoke-Clean
        Write-Step "Copying files to $InstallDir"
        New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
        foreach ($f in 'TermWrap.dll', 'Zydis.dll', 'UmWrap.dll', $ScriptName) {
            $from = Join-Path $stage $f
            if (Test-Path -LiteralPath $from) { Copy-Item -LiteralPath $from -Destination $InstallDir -Force }
        }
        try {
            Register-EventSource
            Set-HookValue $TermSvcParams 'ServiceDll' (ConvertTo-RegPath $InstallDll)
            if ($plan.UmWrap) { Set-HookValue $UmRdpParams 'ServiceDll' (ConvertTo-RegPath $UmWrapDll) }
            Restart-TermService
            if ($plan.UmWrap) { Restart-UmRdpService }
            $problem = Get-InstallProblem
            if ($problem) { throw $problem }
            $ok = $true
        } catch {
            Write-Bad "Install failed: $($_.Exception.Message)"
            [void](Restore-Stock)
            Write-Bad "The files stay in $InstallDir so the failure can be looked at. Windows' System event log may say more."
        }
        if ($ok) {
            Write-Ok "$ProductName is installed and Remote Desktop is up."
            # What the engine itself says about this termsrv.dll
            $rep = Get-LastReport
            if ($rep -and $rep.Current) {
                if ($rep.Id -eq 1) { Write-Ok "Engine report: $($rep.Summary)" }
                else {
                    Write-Bad "Engine report: $($rep.Summary)"
                    ($rep.Text -split "`r?`n") | Select-Object -Skip 1 | ForEach-Object { Write-Bad "  $_" }
                }
            }
            if ($plan.UmWrap) {
                Write-Ok 'UmWrap is installed (camera and USB redirection). USB redirection also needs the group policy settings from the README.'
                $um = Get-UmWrapReport
                if ($um -and $um.Current) {
                    if ($um.Id -eq 11) { Write-Ok "UmWrap report: $($um.Summary)" }
                    else {
                        Write-Bad "UmWrap report: $($um.Summary)"
                        ($um.Text -split "`r?`n") | Select-Object -Skip 1 | ForEach-Object { Write-Bad "  $_" }
                    }
                }
            }
            if ($plan.EndpWrap -and (Install-EndpWrap $stage)) {
                Write-Ok 'EndpWrap is installed (audio recording redirection). It applies to new Remote Desktop sessions.'
            }
        }
    } finally {
        Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
    }
    # Not returned: native tools called on the way (reg, sfc) write to the output stream
    $State.InstallOk = $ok
}

# ---------------------------------------------------------------------------------------------
# Settings
# ---------------------------------------------------------------------------------------------
$Settings = @(
    [pscustomobject]@{ Label = 'Remote Desktop'; Short = 'Remote Desktop'; Key = $TsKey; Name = 'fDenyTSConnections'; On = 0; Off = 1; Default = 1
        Help = 'Allow Remote Desktop connections to this computer.' }
    [pscustomobject]@{ Label = 'One session per user'; Short = 'one session per user'; Key = $TsKey; Name = 'fSingleSessionPerUser'; On = 1; Off = 0; Default = 1
        Help = 'ON: signing in again takes over your existing session. OFF: the same account can have several sessions.' }
    [pscustomobject]@{ Label = 'Network Level Authentication'; Short = 'NLA'; Key = $RdpTcp; Name = 'UserAuthentication'; On = 1; Off = 0; Default = 1
        Help = 'Require sign-in before the session starts. Keep it ON unless an old client cannot connect.' }
    [pscustomobject]@{ Label = 'Device redirection (PnP, cameras)'; Short = 'device redirection'; Key = $RdpTcp; Name = 'fDisablePNPRedir'; On = 0; Off = 1; Default = 0
        Help = 'Lets TermWrap enable Plug and Play device redirection. Needs a service restart to change.' }
)

function Get-SettingState($Setting) {
    $policy = Get-RawValue $TsPolicy $Setting.Name
    $v = $policy
    if ($null -eq $v) { $v = Get-RawValue $Setting.Key $Setting.Name }
    if ($null -eq $v) { $v = $Setting.Default }
    [pscustomobject]@{ IsOn = ($v -eq $Setting.On); Locked = ($null -ne $policy) }
}

function Switch-Setting($Setting) {
    $st = Get-SettingState $Setting
    if ($st.Locked) {
        Write-Bad "'$($Setting.Label)' is set by Group Policy and cannot be changed here."
        return
    }
    $turnOn = -not $st.IsOn
    if ($Setting.Name -eq 'fDenyTSConnections' -and -not $turnOn) {
        Write-Bad 'This turns Remote Desktop OFF. Nobody will be able to connect to this computer.'
        if (Test-InRdpSession) { Write-Bad 'You are connected over Remote Desktop right now.' }
        if (-not (Read-Yes 'Type YES to turn it off')) { Write-Host 'Nothing changed.'; return }
    }
    $value = if ($turnOn) { $Setting.On } else { $Setting.Off }
    Set-ItemProperty -Path $Setting.Key -Name $Setting.Name -Value $value -Type DWord
    if ($Setting.Name -eq 'fDenyTSConnections' -and $turnOn) {
        Get-NetFirewallRule -Name $BuiltinFwRules -ErrorAction SilentlyContinue | Enable-NetFirewallRule
    }
    Write-Ok ("{0}: {1}" -f $Setting.Label, $(if ($turnOn) { 'ON' } else { 'OFF' }))
}

function Show-SettingsMenu {
    while ($true) {
        Write-Host ''
        Write-Host '  Settings'
        Write-Host '  --------'
        for ($i = 0; $i -lt $Settings.Count; $i++) {
            $st = Get-SettingState $Settings[$i]
            $state = if ($st.IsOn) { 'ON ' } else { 'OFF' }
            $lock = if ($st.Locked) { '  (set by Group Policy)' } else { '' }
            Write-Host ("  {0}) {1,-34} {2}{3}" -f ($i + 1), $Settings[$i].Label, $state, $lock)
        }
        Write-Host '  5) Restart the Remote Desktop service (applies everything now)'
        Write-Host '  0) Back'
        Write-Host ''
        Write-Host '  Pick a number to switch a setting on or off. Changes apply to new connections.'
        $c = (Read-Host 'Choice').Trim()
        if ($c -eq '0' -or $c -eq '') { return }
        try {
            if ($c -match '^[1-4]$') {
                $setting = $Settings[[int]$c - 1]
                Write-Host ''
                Write-Host "  $($setting.Help)"
                Switch-Setting $setting
            } elseif ($c -eq '5') {
                if (Confirm-Restart 'This') { Restart-TermService } else { Write-Host 'Nothing changed.' }
            } else {
                Write-Bad "'$c' is not on the menu."
            }
        } catch {
            Write-Bad $_.Exception.Message
        }
    }
}

# ---------------------------------------------------------------------------------------------
# Versions and updates
# ---------------------------------------------------------------------------------------------
function Get-PeBuildTime([string]$Path) {
    # When the dll was built, from its header (UTC). $null when the header holds no real time.
    $b = [IO.File]::ReadAllBytes($Path)
    if ($b.Length -lt 0x40 -or $b[0] -ne 0x4D -or $b[1] -ne 0x5A) { return $null }
    $pe = [BitConverter]::ToInt32($b, 0x3C)
    if ($pe -lt 0 -or $pe + 12 -gt $b.Length) { return $null }
    $t = (New-Object DateTime 1970, 1, 1, 0, 0, 0, ([DateTimeKind]::Utc)).AddSeconds([BitConverter]::ToUInt32($b, $pe + 8))
    if ($t.Year -lt 2020 -or $t -gt [DateTime]::UtcNow.AddDays(1)) { return $null }
    return $t
}

function Get-DllVersion([string]$Path) {
    # Every dll says what it is. A build of a release has that release's tag as its product version
    # (v1.2.3). Any other build, a development build, has something else there: how far it is from
    # the nearest tag (v1.2.3-4-gabcdef12), or "Unknown". The file version string is the commit.
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    $v = (Get-Item -LiteralPath $Path).VersionInfo
    $tag = ([string]$v.ProductVersion).Trim()
    [pscustomobject]@{
        Tag       = $tag
        Commit    = ([string]$v.FileVersion).Trim()
        Built     = Get-PeBuildTime $Path
        IsRelease = [bool](ConvertTo-Version $tag)
    }
}

function Format-Day($Date) { if ($Date) { return $Date.ToString('yyyy-MM-dd') }; return 'an unknown date' }

function Format-Version($v) {
    if ($v.IsRelease) { return $v.Tag }
    return "development build of $(Format-Day $v.Built), $($v.Tag)"
}

function Test-EngineInstalled {
    return ((Test-SamePath (Get-RawValue $TermSvcParams 'ServiceDll') $InstallDll) -and (Test-Path -LiteralPath $InstallDll -PathType Leaf))
}

function Get-InstalledVersion {
    if (-not (Test-EngineInstalled)) { return $null }
    return Get-DllVersion $InstallDll
}

function Get-InstalledExtras {
    [pscustomobject]@{
        UmWrap   = ((Get-RawValue $UmRdpParams 'ServiceDll') -match 'UmWrap\.dll')
        EndpWrap = ((Get-RawValue $RdpTcp 'AudioEnumeratorDll') -ieq 'EndpWrap.dll')
    }
}

function ConvertTo-Version([string]$Tag) {
    # v1.2.3 or v1.2.3-pre.4 (v1.2 counts as v1.2.0). Anything else is not the name of a release
    # and gives $null: a development build, which has no place in the release numbering.
    if ($Tag -notmatch '^v?(\d+)\.(\d+)(?:\.(\d+))?(?:-([0-9A-Za-z.]+))?$') { return $null }
    $patch = if ($Matches[3]) { [int]$Matches[3] } else { 0 }
    [pscustomobject]@{ Numbers = @([int]$Matches[1], [int]$Matches[2], $patch); Pre = [string]$Matches[4] }
}

function Compare-Version([string]$A, [string]$B) {
    # 1 when A is newer than B, -1 when older, 0 when the same; $null when one cannot be compared
    $x = ConvertTo-Version $A
    $y = ConvertTo-Version $B
    if (-not $x -or -not $y) { return $null }
    for ($i = 0; $i -lt 3; $i++) {
        if ($x.Numbers[$i] -ne $y.Numbers[$i]) { return [Math]::Sign($x.Numbers[$i] - $y.Numbers[$i]) }
    }
    # A pre-release comes before the release it leads to: v1.0.0-pre.2 < v1.0.0
    if (-not $x.Pre -and -not $y.Pre) { return 0 }
    if (-not $x.Pre) { return 1 }
    if (-not $y.Pre) { return -1 }
    $p = @($x.Pre -split '\.')
    $q = @($y.Pre -split '\.')
    for ($i = 0; $i -lt [Math]::Max($p.Count, $q.Count); $i++) {
        if ($i -ge $p.Count) { return -1 }
        if ($i -ge $q.Count) { return 1 }
        if ($p[$i] -eq $q[$i]) { continue }
        $pn = $p[$i] -match '^\d+$'
        $qn = $q[$i] -match '^\d+$'
        if ($pn -and $qn) { return [Math]::Sign([int]$p[$i] - [int]$q[$i]) }
        if ($pn) { return -1 }
        if ($qn) { return 1 }
        return [Math]::Sign([string]::CompareOrdinal($p[$i], $q[$i]))
    }
    return 0
}

function ConvertTo-UtcDate($Value) {
    if ($Value -is [DateTime]) { return $Value.ToUniversalTime() }
    $date = [DateTime]::MinValue
    if ($Value -and [DateTime]::TryParse([string]$Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal, [ref]$date)) { return $date }
    return $null
}

function Get-ReleaseTags {
    # The published releases of $ReleaseRepo: tag, pre-release or not, and when it was published (UTC)
    $oldProgress = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        try {
            $list = Invoke-RestMethod -Uri "https://api.github.com/repos/$ReleaseRepo/releases?per_page=30" -Headers @{ 'User-Agent' = 'SetupMenu'; 'Accept' = 'application/vnd.github+json' } -TimeoutSec 20
            return @($list | Where-Object { -not $_.draft } | ForEach-Object {
                [pscustomobject]@{ Tag = [string]$_.tag_name; Pre = [bool]$_.prerelease; Published = (ConvertTo-UtcDate $_.published_at) }
            })
        } catch {
            $why = $_.Exception.Message
        }
        # GitHub limits how often that list may be asked for from one address. The newest full
        # release needs no list: its address redirects to the page of that release, and the date
        # of its checksum file stands in for the date of the release.
        try {
            $req = [Net.WebRequest]::Create("https://github.com/$ReleaseRepo/releases/latest")
            $req.AllowAutoRedirect = $false
            $req.Method = 'HEAD'
            $req.Timeout = 20000
            $req.UserAgent = 'SetupMenu'
            $resp = $req.GetResponse()
            $location = [string]$resp.Headers['Location']
            $resp.Close()
            if ($location -match '/releases/tag/([^/?#]+)$') {
                $tag = [uri]::UnescapeDataString($Matches[1])
                $published = $null
                try {
                    $req = [Net.WebRequest]::Create("https://github.com/$ReleaseRepo/releases/download/$tag/$ReleaseZip.sha256")
                    $req.Method = 'HEAD'
                    $req.Timeout = 20000
                    $req.UserAgent = 'SetupMenu'
                    $resp = $req.GetResponse()
                    $published = ConvertTo-UtcDate ([string]$resp.Headers['Last-Modified'])
                    $resp.Close()
                } catch { }
                return @([pscustomobject]@{ Tag = $tag; Pre = $false; Published = $published })
            }
        } catch { }
        throw "Could not ask GitHub for the releases of $ReleaseRepo ($why)."
    } finally {
        $ProgressPreference = $oldProgress
    }
}

function Select-NewestTag($Releases, [bool]$IncludePre) {
    # The highest version among the releases, not the most recently published one
    $best = $null
    foreach ($r in @($Releases)) {
        if ($r.Pre -and -not $IncludePre) { continue }
        if (-not (ConvertTo-Version $r.Tag)) { continue }
        if (-not $best -or (Compare-Version $r.Tag $best) -gt 0) { $best = $r.Tag }
    }
    return $best
}

function Get-ReleaseDate($Releases, [string]$Tag) {
    foreach ($r in @($Releases)) { if ($r.Tag -eq $Tag) { return $r.Published } }
    return $null
}

function Get-UpdateState {
    # What is installed, what the newest release is, and what follows from that:
    #   NotInstalled | NoRelease | UpToDate | Newer | Unknown (a development build, and a date is missing)
    # A build of a release is compared by version. A development build is outside the release
    # numbering: the newest release is newer when it was published after that build was made.
    # NewerPre: a pre-release newer than both. It is named, never installed without being asked for.
    $s = [pscustomobject]@{ Installed = $null; Commit = $null; Built = $null; IsRelease = $false; Newest = $null; NewestDate = $null; NewerPre = $null; Result = 'NotInstalled' }
    $installed = Get-InstalledVersion
    if (-not $installed) { return $s }
    $s.Installed = $installed.Tag
    $s.Commit = $installed.Commit
    $s.Built = $installed.Built
    $s.IsRelease = [bool]$installed.IsRelease
    $releases = @(Get-ReleaseTags)
    if ($s.IsRelease) {
        # Someone on a pre-release is offered pre-releases too; someone on a release only releases
        $onPre = $installed.Tag -match '-'
        $s.Newest = Select-NewestTag $releases $onPre
        if (-not $onPre) {
            $pre = Select-NewestTag $releases $true
            if ($pre -and $pre -ne $s.Newest -and (Compare-Version $pre $installed.Tag) -gt 0) { $s.NewerPre = $pre }
        }
        $s.NewestDate = Get-ReleaseDate $releases $s.Newest
        if (-not $s.Newest) { $s.Result = 'NoRelease' }
        elseif ((Compare-Version $s.Newest $installed.Tag) -gt 0) { $s.Result = 'Newer' }
        else { $s.Result = 'UpToDate' }
        return $s
    }
    $s.Newest = Select-NewestTag $releases $false
    $s.NewestDate = Get-ReleaseDate $releases $s.Newest
    $pre = Select-NewestTag $releases $true
    if ($pre -and $pre -ne $s.Newest -and $s.Built -and (Get-ReleaseDate $releases $pre) -gt $s.Built) { $s.NewerPre = $pre }
    if (-not $s.Newest) { $s.Result = 'NoRelease' }
    elseif (-not $s.Built -or -not $s.NewestDate) { $s.Result = 'Unknown' }
    elseif ($s.NewestDate -gt $s.Built) { $s.Result = 'Newer' }
    else { $s.Result = 'UpToDate' }
    return $s
}

function Show-UpdateState($s) {
    $what = $s.Installed
    if ($s.Result -ne 'NotInstalled' -and -not $s.IsRelease) { $what = "a development build of $(Format-Day $s.Built) ($($s.Installed), commit $($s.Commit))" }
    $release = "$($s.Newest)$(if ($s.NewestDate) { " of $(Format-Day $s.NewestDate)" })"
    switch ($s.Result) {
        'NotInstalled' { Write-Host "$ProductName is not installed on this computer. Use Install." }
        'NoRelease'    { Write-Host "Installed: $what. https://github.com/$ReleaseRepo has no full release yet." }
        'Unknown'      {
            $why = if (-not $s.Built) { 'the build does not say when it was made' } else { 'GitHub did not say when the release was published' }
            Write-Bad "Installed: $what. The newest release is $release, but which of the two is newer cannot be told: $why."
            Write-Host "To install the release anyway: $ScriptName -Action Update -Tag $($s.Newest)"
        }
        'UpToDate'     {
            if ($s.IsRelease) { Write-Ok "Installed: $what. That is the newest release." }
            else { Write-Ok "Installed: $what. It was made after the newest release, $release, so there is nothing newer." }
        }
        'Newer'        {
            if ($s.IsRelease) { Write-Bad "Installed: $what. A newer release is available: $release." }
            else { Write-Bad "Installed: $what. Release $release was published after it, so it counts as newer." }
        }
    }
    if ($s.NewerPre) { Write-Host "There is a newer pre-release, $($s.NewerPre). To try it: $ScriptName -Action Update -Tag $($s.NewerPre)" }
}

function Invoke-Update([string]$Release) {
    # Fetch that release and let its own SetupMenu.cmd install it: a newer release may install
    # differently than this script knows. The same parts stay installed as now.
    $extras = Get-InstalledExtras
    $setupArgs = '-Action Install -Extras None'
    if ($extras.UmWrap) { $setupArgs += ' -WithUmWrap' }
    if ($extras.EndpWrap) { $setupArgs += ' -WithEndpWrap' }
    $dir = Get-Release $Release
    $new = Join-Path $dir $ScriptName
    if (-not (Test-Path -LiteralPath $new -PathType Leaf)) { throw "Release $Release has no $ScriptName." }
    Write-Step "Installing $Release with its own $ScriptName"
    & $env:ComSpec /c "`"$new`" $setupArgs" | Out-Host
    $State.InstallOk = ($LASTEXITCODE -eq 0)
    if ($State.InstallOk) { Write-Ok "Updated to $Release." } else { Write-Bad "The update to $Release did not succeed; see above." }
}

# ---------------------------------------------------------------------------------------------
# Menu
# ---------------------------------------------------------------------------------------------
function Wait-Enter { [void](Read-Host 'Press Enter to go back to the menu') }

function Invoke-InstallFromMenu {
    $src = Find-Source
    Write-Host ''
    if ($src) {
        $plan = Get-Plan $src
        Test-Source $src
        Write-Host "  Windows  : $($plan.Edition.Name), $($src.Arch)"
        Write-Host "  From     : $($src.Dir)"
        $what = @('TermWrap (the engine)')
        if ($plan.UmWrap) { $what += 'UmWrap (camera and USB redirection)' }
        if ($plan.EndpWrap) { $what += 'EndpWrap (audio recording redirection)' }
        Write-Host "  Installs : $($what -join ', ')"
        if ($plan.Edition.NeedsExtras) { Write-Host '             UmWrap and EndpWrap add what this edition of Windows leaves out.' }
        foreach ($n in $plan.Notes) { Write-Bad $n }
    } else {
        Write-Host "  There are no dlls next to this script, so the newest release will be downloaded from"
        Write-Host "  https://github.com/$ReleaseRepo/releases and checked against its SHA-256."
    }
    if (-not (Confirm-Restart 'Installing')) { Write-Host 'Nothing changed.'; return }
    Invoke-Install
}

function Invoke-UpdateFromMenu {
    Write-Host ''
    $s = Get-UpdateState
    Show-UpdateState $s
    if ($s.Result -ne 'Newer' -and $s.Result -ne 'Unknown') { return }
    Write-Host "  Updating downloads $($s.Newest) from https://github.com/$ReleaseRepo/releases, checks its SHA-256"
    Write-Host '  and installs it in place of what is there now.'
    if (-not (Confirm-Restart 'Updating')) { Write-Host 'Nothing changed.'; return }
    Invoke-Update $s.Newest
    if ($State.InstallOk) {
        # This menu is the old version's. The new one is in the install folder.
        Write-Host ''
        Write-Host "  This window still shows the old setup. Start $ScriptName again from $InstallDir to use the new one."
        $State.Leave = $true
    }
}

function Show-Menu {
    while ($true) {
        try { Clear-Host } catch { }
        Write-Host ''
        Write-Host "  $ProductName setup$(if ($ReleaseTag) { "  ($ReleaseTag)" })"
        Write-Host "  $CreditLine"
        Write-Host '  ------------------------------------------------------------------'
        try { Show-Summary } catch { Write-Bad $_.Exception.Message }
        Write-Host ''
        Write-Host '  1) Status           everything this script knows about the machine'
        Write-Host '  2) Install / repair start from stock, then install TermWrap'
        Write-Host '  3) Settings         Remote Desktop options'
        Write-Host '  4) Uninstall        back to stock Windows'
        Write-Host '  5) Update           look for a newer release and install it'
        Write-Host '  6) Exit'
        Write-Host ''
        $c = (Read-Host 'Choice').Trim()
        try {
            switch ($c) {
                '1' { Show-Status; Wait-Enter }
                '2' { Invoke-InstallFromMenu; Wait-Enter }
                '3' { Show-SettingsMenu }
                '4' {
                    if (Confirm-Restart 'Uninstalling') { Invoke-Clean } else { Write-Host 'Nothing changed.' }
                    Wait-Enter
                }
                '5' { Invoke-UpdateFromMenu; Wait-Enter; if ($State.Leave) { return } }
                '6' { return }
                default { }
            }
        } catch {
            Write-Bad $_.Exception.Message
            Wait-Enter
        }
    }
}

# ---------------------------------------------------------------------------------------------
# Entry point (skipped when the script is dot-sourced, e.g. by a test)
# ---------------------------------------------------------------------------------------------
function Get-RelaunchArguments {
    # This run's arguments again, for the elevated copy. Values go in single quotes: the batch
    # part hands the whole line to PowerShell inside double quotes.
    $a = @('-Action', $Action, '-Extras', $Extras)
    if ($WithUmWrap) { $a += '-WithUmWrap' }
    if ($WithEndpWrap) { $a += '-WithEndpWrap' }
    foreach ($p in @(@('-Source', $Source), @('-Tag', $Tag))) {
        if ($p[1]) { $a += @($p[0], ("'" + ([string]$p[1]).Replace("'", "''") + "'")) }
    }
    return $a -join ' '
}

function Invoke-Main {
    # The result goes into $State.ExitCode, not the output: native tools called on the way write there
    $State.ExitCode = 1
    if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
        Write-Bad 'This is a 32-bit PowerShell on 64-bit Windows. Run it from the 64-bit PowerShell, or start SetupMenu.cmd, which picks the right one.'
        return
    }
    if ($Action -eq 'CheckUpdate') {
        # Only reads and asks GitHub: no administrator rights needed
        try {
            $s = Get-UpdateState
            Show-UpdateState $s
            $State.ExitCode = if ($s.Result -eq 'Newer') { 2 } else { 0 }
        } catch { Write-Bad $_.Exception.Message }
        return
    }
    if (-not (Test-Admin)) {
        if (-not $Interactive) {
            Write-Bad 'Run this from an elevated prompt (Run as administrator).'
            return
        }
        # Ask for administrator rights and continue in the new window. With no file to start
        # (the text was piped to iex), the release is downloaded first and its copy is started.
        $file = $ScriptFile
        try {
            if (-not $file) {
                $file = Join-Path (Get-Release) $ScriptName
                if (-not (Test-Path -LiteralPath $file)) { throw "The release has no $ScriptName." }
            }
            Start-Process -FilePath $env:ComSpec -Verb RunAs -ArgumentList ('/c ""{0}" {1}"' -f $file, (Get-RelaunchArguments)) | Out-Null
            $State.ExitCode = 0
        } catch {
            Write-Bad "Administrator rights are needed and were not given, or the script could not be started: $($_.Exception.Message)"
        }
        return
    }

    $State.ExitCode = 0
    try {
        switch ($Action) {
            'Menu'      { Show-Menu }
            'Settings'  { Show-SettingsMenu }
            'Status'    { Show-Status }
            'Install'   { Invoke-Install; if (-not $State.InstallOk) { $State.ExitCode = 1 }; Show-Status }
            'Update'    {
                if ($AskedTag) {
                    # A release named with -Tag is installed whatever is there now (also an older one)
                    if (-not (Test-EngineInstalled)) { throw "$ProductName is not installed on this computer. Use -Action Install." }
                    Invoke-Update $AskedTag
                    if (-not $State.InstallOk) { $State.ExitCode = 1 }
                } else {
                    $s = Get-UpdateState
                    Show-UpdateState $s
                    if ($s.Result -eq 'Newer') {
                        Invoke-Update $s.Newest
                        if (-not $State.InstallOk) { $State.ExitCode = 1 }
                    } elseif ($s.Result -eq 'Unknown') {
                        Write-Bad 'Nothing was changed.'
                        $State.ExitCode = 2
                    } elseif ($s.Result -eq 'NotInstalled') { $State.ExitCode = 1 }
                }
            }
            default     { Invoke-Clean; Show-Status }   # Uninstall / Clean
        }
    } catch {
        Write-Bad $_.Exception.Message
        $State.ExitCode = 1
    }
}

if ($MyInvocation.InvocationName -eq '.') { return }

Invoke-Main
# Started from the file: hand the result to cmd. Piped to iex: leave the PowerShell window open.
if ($ScriptFile) { exit $State.ExitCode }
