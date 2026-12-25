<#
.SYNOPSIS
    Menu-driven setup for TermWrap: status, install or repair, settings, uninstall.

.DESCRIPTION
    Run it with no arguments (or double-click TermWrap-Setup.cmd) for a numbered menu.
    It asks for administrator rights by itself.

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
    Menu (default) | Status | Install | Uninstall | Settings. Clean is the old name of Uninstall.
    Status, Install and Uninstall run without questions, for use from other scripts.

.PARAMETER Source
    Folder with TermWrap.dll (and Zydis.dll, UmWrap.dll if used). Default: the script's folder,
    its parent, or the repo's build output (..\x64\Release).

.PARAMETER WithUmWrap
    Also install UmWrap.dll (camera and USB redirection on Home and Server editions).

.PARAMETER ProductName
.PARAMETER InstallDir
.PARAMETER DataDir
    Name and folders, for projects that ship TermWrap under their own name.
    Defaults: TermWrap, %ProgramFiles%\RDP Wrapper, %ProgramData%\TermWrap.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\TermWrap-Setup.ps1
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\TermWrap-Setup.ps1 -Action Install -Source C:\Downloads\TermWrap\x64

.NOTES
    TermWrap is by llccd and contributors: https://github.com/llccd/TermWrap
    This script was contributed from TermServ Manager: https://github.com/iamromulan/TermServ-Manager
    64-bit Windows only (x64, ARM64). On 32-bit Windows use the .reg files from the release.
#>
[CmdletBinding()]
param(
    [ValidateSet('Menu', 'Status', 'Install', 'Uninstall', 'Clean', 'Settings')]
    [string]$Action = 'Menu',
    [string]$Source,
    [switch]$WithUmWrap,
    [string]$ProductName = 'TermWrap',
    [string]$InstallDir,
    [string]$DataDir
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

if (-not $InstallDir) { $InstallDir = Join-Path $env:ProgramFiles 'RDP Wrapper' }
if (-not $DataDir)    { $DataDir = Join-Path $env:ProgramData $ProductName }
$InstallDir  = $InstallDir.TrimEnd('\')
$InstallDll  = Join-Path $InstallDir 'TermWrap.dll'
$UmWrapDll   = Join-Path $InstallDir 'UmWrap.dll'
$Sys32       = Join-Path $env:SystemRoot 'System32'
$SysWow      = Join-Path $env:SystemRoot 'SysWOW64'
$Interactive = ($Action -eq 'Menu' -or $Action -eq 'Settings')
$CreditLine  = 'TermWrap by llccd and contributors - https://github.com/llccd/TermWrap'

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
        # UmWrap is only needed where Windows does not have camera/USB redirection built in
        NeedsUmWrap = ($id -like 'Core*' -or $id -like 'Server*')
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
    $line = "  Remote Desktop : {0}, service {1}, {2}" -f $(if ($rdp) { 'on' } else { 'OFF' }), $svc.Status.ToString().ToLower(),
        $(if ($listen) { "listening on port $(Get-RdpPort)" } else { 'NOT listening' })
    if ($rdp -and -not $listen) { Write-Host $line -ForegroundColor Yellow } else { Write-Host $line }
    Show-LastReport
}

function Show-Status {
    $s = Get-State
    $ed = Get-Edition
    $svc = Get-CimInstance Win32_Service -Filter "Name='TermService'"
    $loaded = @(Get-LoadedWrappers 'TermService') + @(Get-LoadedWrappers 'UmRdpService')
    Write-Host ''
    Write-Host ("Windows          : {0} ({1})" -f $ed.Name, $ed.EditionId)
    Write-Host ("Engine           : {0}" -f (Get-Engine $s.TermServiceDll))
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
    $a = Read-Host 'Type YES to continue'
    return ($a -ceq 'YES')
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
            Write-Bad "Could not remove $p (still in use?). Delete it after the next reboot."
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
# Install
# ---------------------------------------------------------------------------------------------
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

function Test-LoadLibrary([string]$Path) {
    # Zydis.dll is a plain library, so loading it here is safe. It fails when its own
    # dependencies (the Visual C++ runtime) are missing, which would also stop TermService.
    if (-not ('TermWrapSetup.Native' -as [type])) {
        Add-Type -Namespace TermWrapSetup -Name Native -MemberDefinition @'
[DllImport("kernel32", SetLastError = true, CharSet = CharSet.Unicode)] public static extern IntPtr LoadLibraryW(string path);
[DllImport("kernel32")] public static extern bool FreeLibrary(IntPtr h);
'@
    }
    $h = [TermWrapSetup.Native]::LoadLibraryW($Path)
    if ($h -eq [IntPtr]::Zero) { return $false }
    [void][TermWrapSetup.Native]::FreeLibrary($h)
    return $true
}

function Find-Source {
    $arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'ARM64' } else { 'x64' }
    $candidates = @()
    if ($Source) {
        $candidates += [pscustomobject]@{ Dir = $Source; Zydis = (Join-Path $Source 'Zydis.dll') }
    } else {
        $parent = Split-Path $PSScriptRoot -Parent
        foreach ($d in @($PSScriptRoot, (Join-Path $PSScriptRoot $arch), $parent, (Join-Path $parent $arch))) {
            $candidates += [pscustomobject]@{ Dir = $d; Zydis = (Join-Path $d 'Zydis.dll') }
        }
        # Repo build output: the static build first (msbuild /p:StaticZydis=true, no Zydis.dll needed), then the default one
        $static = Join-Path $parent "$arch\ReleaseStatic"
        $candidates += [pscustomobject]@{ Dir = $static; Zydis = (Join-Path $static 'Zydis.dll') }
        $candidates += [pscustomobject]@{ Dir = (Join-Path $parent "$arch\Release"); Zydis = (Join-Path $parent 'zydis\msvc\bin\ReleaseX64\Zydis.dll') }
    }
    foreach ($c in $candidates) {
        $tw = Join-Path $c.Dir 'TermWrap.dll'
        if (Test-Path -LiteralPath $tw) {
            $um = Join-Path $c.Dir 'UmWrap.dll'
            return [pscustomobject]@{
                Dir      = $c.Dir
                TermWrap = $tw
                Zydis    = $(if (Test-Path -LiteralPath $c.Zydis) { $c.Zydis } else { $null })
                UmWrap   = $(if (Test-Path -LiteralPath $um) { $um } else { $null })
                Arch     = $arch
            }
        }
    }
    throw "TermWrap.dll not found. Put this script next to the DLLs, or pass -Source <folder>. Looked in: $(($candidates | ForEach-Object { $_.Dir }) -join '; ')"
}

function Test-Source($Src, [bool]$UmWrap) {
    # Everything that can be checked before touching the system
    $want = if ($Src.Arch -eq 'ARM64') { 0xAA64 } else { 0x8664 }
    $got = Get-PeMachine $Src.TermWrap
    if ($got -ne $want) {
        throw ("{0} is not a {1} build (machine type 0x{2:X4}). Use the DLLs for this Windows architecture." -f $Src.TermWrap, $Src.Arch, $got)
    }
    if (Test-NeedsZydis $Src.TermWrap) {
        if (-not $Src.Zydis) { throw "This TermWrap.dll needs Zydis.dll, and it is not in $($Src.Dir)." }
        if (-not (Test-LoadLibrary $Src.Zydis)) {
            throw 'Zydis.dll cannot be loaded. Install the Visual C++ v14 Redistributable first: https://learn.microsoft.com/cpp/windows/latest-supported-vc-redist'
        }
    }
    if ($UmWrap) {
        if (-not $Src.UmWrap) { throw "UmWrap.dll is not in $($Src.Dir)." }
        $got = Get-PeMachine $Src.UmWrap
        if ($got -ne $want) {
            throw ("{0} is not a {1} build (machine type 0x{2:X4}). Use the DLLs for this Windows architecture." -f $Src.UmWrap, $Src.Arch, $got)
        }
    }
}

function Copy-EngineFiles($Src, [string]$Destination, [bool]$UmWrap) {
    New-Item -ItemType Directory -Force -Path $Destination | Out-Null
    Copy-Item -LiteralPath $Src.TermWrap -Destination $Destination -Force
    if ($Src.Zydis) { Copy-Item -LiteralPath $Src.Zydis -Destination $Destination -Force }
    if ($UmWrap) { Copy-Item -LiteralPath $Src.UmWrap -Destination $Destination -Force }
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
        Restart-TermService
        Write-Ok 'Back to stock. Remote Desktop works as it does without a wrapper (one session at a time).'
        return $true
    } catch {
        Write-Bad "Could not restart TermService: $($_.Exception.Message)"
        Write-Bad 'The registry is back to stock. Reboot to get Remote Desktop back.'
        return $false
    }
}

function Invoke-Install([bool]$UmWrap = $false) {
    $src = Find-Source
    Test-Source $src $UmWrap
    Write-Step "Installing from $($src.Dir)"

    # Work from a private copy: the source may sit inside a folder that Clean removes
    $stage = Join-Path $env:TEMP ('termwrap-setup-' + [guid]::NewGuid().ToString('N'))
    Copy-EngineFiles $src $stage $UmWrap
    $staged = [pscustomobject]@{
        TermWrap = (Join-Path $stage 'TermWrap.dll')
        Zydis    = $(if ($src.Zydis) { Join-Path $stage 'Zydis.dll' } else { $null })
        UmWrap   = $(if ($UmWrap) { Join-Path $stage 'UmWrap.dll' } else { $null })
    }

    $script:InstallOk = $false
    $ok = $false
    try {
        Invoke-Clean
        Write-Step "Copying files to $InstallDir"
        Copy-EngineFiles $staged $InstallDir $UmWrap
        try {
            Register-EventSource
            Set-HookValue $TermSvcParams 'ServiceDll' (ConvertTo-RegPath $InstallDll)
            if ($UmWrap) { Set-HookValue $UmRdpParams 'ServiceDll' (ConvertTo-RegPath $UmWrapDll) }
            Restart-TermService
            if ($UmWrap) { Restart-UmRdpService }
            $problem = Get-InstallProblem
            if ($problem) { throw $problem }
            $ok = $true
        } catch {
            Write-Bad "Install failed: $($_.Exception.Message)"
            [void](Restore-Stock)
            Write-Bad "The files stay in $InstallDir so the failure can be looked at. Windows' System event log may say more."
        }
    } finally {
        Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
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
        if ($UmWrap) {
            Write-Ok 'UmWrap is installed. USB redirection also needs the group policy settings from the README.'
            $um = Get-UmWrapReport
            if ($um -and $um.Current) {
                if ($um.Id -eq 11) { Write-Ok "UmWrap report: $($um.Summary)" }
                else {
                    Write-Bad "UmWrap report: $($um.Summary)"
                    ($um.Text -split "`r?`n") | Select-Object -Skip 1 | ForEach-Object { Write-Bad "  $_" }
                }
            }
        }
    }
    # Not returned: native tools called on the way (reg, sfc) write to the output stream
    $script:InstallOk = $ok
}

# ---------------------------------------------------------------------------------------------
# Settings
# ---------------------------------------------------------------------------------------------
$Settings = @(
    [pscustomobject]@{ Label = 'Remote Desktop'; Key = $TsKey; Name = 'fDenyTSConnections'; On = 0; Off = 1; Default = 1
        Help = 'Allow Remote Desktop connections to this computer.' }
    [pscustomobject]@{ Label = 'One session per user'; Key = $TsKey; Name = 'fSingleSessionPerUser'; On = 1; Off = 0; Default = 1
        Help = 'ON: signing in again takes over your existing session. OFF: the same account can have several sessions.' }
    [pscustomobject]@{ Label = 'Network Level Authentication'; Key = $RdpTcp; Name = 'UserAuthentication'; On = 1; Off = 0; Default = 1
        Help = 'Require sign-in before the session starts. Keep it ON unless an old client cannot connect.' }
    [pscustomobject]@{ Label = 'Device redirection (PnP, cameras)'; Key = $RdpTcp; Name = 'fDisablePNPRedir'; On = 0; Off = 1; Default = 0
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
        if ((Read-Host 'Type YES to turn it off') -cne 'YES') { Write-Host 'Nothing changed.'; return }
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
# Menu
# ---------------------------------------------------------------------------------------------
function Wait-Enter { [void](Read-Host 'Press Enter to go back to the menu') }

function Invoke-InstallFromMenu {
    $src = Find-Source
    $um = [bool]$WithUmWrap
    $ed = Get-Edition
    if (-not $um -and $ed.NeedsUmWrap -and $src.UmWrap) {
        Write-Host ''
        Write-Host "This is $($ed.Name). UmWrap adds camera and USB redirection, which this edition lacks."
        $um = ((Read-Host 'Install UmWrap too? [y/N]') -match '^[yY]')
    }
    Test-Source $src $um
    if (-not (Confirm-Restart 'Installing')) { Write-Host 'Nothing changed.'; return }
    Invoke-Install $um
}

function Show-Menu {
    while ($true) {
        try { Clear-Host } catch { }
        Write-Host ''
        Write-Host "  $ProductName setup"
        Write-Host "  $CreditLine"
        Write-Host '  ------------------------------------------------------------------'
        try { Show-Summary } catch { Write-Bad $_.Exception.Message }
        Write-Host ''
        Write-Host '  1) Status           everything this script knows about the machine'
        Write-Host '  2) Install / repair start from stock, then install TermWrap'
        Write-Host '  3) Settings         Remote Desktop options'
        Write-Host '  4) Uninstall        back to stock Windows'
        Write-Host '  5) Exit'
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
                '5' { return }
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
if ($MyInvocation.InvocationName -eq '.') { return }

if (-not [Environment]::Is64BitOperatingSystem -or -not [Environment]::Is64BitProcess) {
    Write-Bad 'This script needs 64-bit Windows and 64-bit PowerShell. On 32-bit Windows use the .reg files from the release.'
    exit 1
}
if (-not (Test-Admin)) {
    if ($Interactive) {
        # Ask for administrator rights and continue in the new window
        $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-Action', $Action,
                     '-ProductName', "`"$ProductName`"", '-InstallDir', "`"$InstallDir`"", '-DataDir', "`"$DataDir`"")
        if ($Source) { $argList += @('-Source', "`"$Source`"") }
        if ($WithUmWrap) { $argList += '-WithUmWrap' }
        try { Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $argList | Out-Null; exit 0 }
        catch { Write-Bad 'Administrator rights are needed and were not given.'; exit 1 }
    }
    Write-Bad 'Run this from an elevated PowerShell (Run as administrator).'
    exit 1
}

$exit = 0
try {
    switch ($Action) {
        'Menu'      { Show-Menu }
        'Settings'  { Show-SettingsMenu }
        'Status'    { Show-Status }
        'Install'   { Invoke-Install ([bool]$WithUmWrap); if (-not $script:InstallOk) { $exit = 1 }; Show-Status }
        default     { Invoke-Clean; Show-Status }   # Uninstall / Clean
    }
} catch {
    Write-Bad $_.Exception.Message
    $exit = 1
}
exit $exit
