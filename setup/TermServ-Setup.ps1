<#
.SYNOPSIS
    TermServ Manager setup: status, clean-to-stock, install and uninstall of the TermWrap engine.

.DESCRIPTION
    Rule: every install starts from zero. "Install" always runs "Clean" first, so the result is the
    same no matter what was on the machine before (RDP Wrapper, TermWrap, an earlier TermServ Manager,
    a half-finished install, ...).

    Clean:
      * backs up everything it is about to change to %ProgramData%\TermServ Manager\backups\<timestamp>\
      * resets TermService and UmRdpService ServiceDll and the RDP-Tcp AudioEnumeratorDll to stock
      * removes RDP Wrapper / TermWrap / TermServ Manager files and any autoupdate scheduled task
      * removes RDPWInst's own "Remote Desktop" firewall rules, but only once Windows' built-in
        Remote Desktop rules are enabled, so RDP stays reachable
      * checks termsrv.dll's signature and repairs it with SFC if it was patched on disk
      * restarts TermService (this drops every RDP session; run it from the console)
    It never turns RDP off and leaves the admin's RDP settings alone (fDenyTSConnections, NLA,
    fSingleSessionPerUser, port, ...). This is the big difference from "RDPWInst -u", which sets
    fDenyTSConnections=1.

.PARAMETER Action
    Status (default) | Clean | Install | Uninstall. Uninstall is Clean.

.PARAMETER Source
    Folder holding TermWrap.dll and Zydis.dll for Install. Default: the repo's build output
    (..\x64\Release, with Zydis.dll from ..\zydis\msvc\bin\ReleaseX64).

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\TermServ-Setup.ps1 -Action Install
#>
[CmdletBinding()]
param(
    [ValidateSet('Status', 'Clean', 'Install', 'Uninstall')]
    [string]$Action = 'Status',
    [string]$Source
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$ProductName  = 'TermServ Manager'
$InstallDir   = Join-Path $env:ProgramFiles $ProductName
$InstallDll   = '%ProgramFiles%\' + $ProductName + '\TermWrap.dll'
$DataDir      = Join-Path $env:ProgramData $ProductName
$Sys32        = Join-Path $env:SystemRoot 'System32'
$SysWow       = Join-Path $env:SystemRoot 'SysWOW64'

$Stock = @{
    TermService  = '%SystemRoot%\System32\termsrv.dll'
    UmRdpService = '%SystemRoot%\System32\umrdp.dll'
    Audio        = 'rdpendp.dll'
}
$TermSvcParams = 'HKLM:\SYSTEM\CurrentControlSet\Services\TermService\Parameters'
$UmRdpParams   = 'HKLM:\SYSTEM\CurrentControlSet\Services\UmRdpService\Parameters'
$RdpTcp        = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp'

# Folders and loose files that RDP Wrapper-style tools leave behind
$WrapperDirs  = @((Join-Path $env:ProgramFiles 'RDP Wrapper'), $InstallDir)
$WrapperFiles = @(
    (Join-Path $Sys32 'rdpwrap.dll'), (Join-Path $Sys32 'rdpwrap.ini'),
    (Join-Path $Sys32 'TermWrap.dll'), (Join-Path $Sys32 'UmWrap.dll'),
    (Join-Path $Sys32 'EndpWrap.dll'), (Join-Path $SysWow 'EndpWrap.dll')
)
$TaskPattern = 'rdpwrap|RDP Wrapper|autoupdate\.bat|RDPWInst|TermWrap'

function Write-Step([string]$m) { Write-Host "[*] $m" }
function Write-Ok([string]$m)   { Write-Host "[+] $m" -ForegroundColor Green }
function Write-Bad([string]$m)  { Write-Host "[-] $m" -ForegroundColor Yellow }

function Assert-Admin {
    $p = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Run this from an elevated PowerShell (Run as administrator).'
    }
    if (-not [Environment]::Is64BitOperatingSystem -or -not [Environment]::Is64BitProcess) {
        throw 'Only 64-bit Windows with 64-bit PowerShell is supported for now.'
    }
}

function Get-RawValue([string]$Key, [string]$Name) {
    # Read without expanding %vars%, so we see exactly what is stored
    $k = Get-Item -LiteralPath $Key -ErrorAction SilentlyContinue
    if (-not $k) { return $null }
    return $k.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
}

function Test-SamePath([string]$a, [string]$b) {
    if (-not $a -or -not $b) { return $false }
    return [Environment]::ExpandEnvironmentVariables($a).TrimEnd('\') -ieq [Environment]::ExpandEnvironmentVariables($b).TrimEnd('\')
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
        RdpEnabled      = ((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server').fDenyTSConnections -eq 0)
    }
}

function Show-Status {
    $s = Get-State
    $svc = Get-CimInstance Win32_Service -Filter "Name='TermService'"
    $listener = (& "$Sys32\query.exe" session 2>$null | Select-String -Pattern '^\s*rdp-tcp\s+\d+\s+Listen' -Quiet)
    $engine = 'stock (no wrapper)'
    if (Test-SamePath $s.TermServiceDll $InstallDll) { $engine = "$ProductName (TermWrap)" }
    elseif ($s.TermServiceDll -match 'rdpwrap') { $engine = 'RDP Wrapper' }
    elseif (-not (Test-SamePath $s.TermServiceDll $Stock.TermService)) { $engine = 'UNKNOWN wrapper' }

    Write-Host ''
    Write-Host ("Engine           : {0}" -f $engine)
    Write-Host ("TermService      : {0} (PID {1}), ServiceDll = {2}" -f $svc.State, $svc.ProcessId, $s.TermServiceDll)
    Write-Host ("UmRdpService     : ServiceDll = {0}" -f $s.UmRdpServiceDll)
    Write-Host ("AudioEnumerator  : {0}" -f $s.AudioEnumerator)
    Write-Host ("termsrv.dll      : {0}, signature {1}" -f $s.TermsrvVersion, $s.TermsrvSigned)
    Write-Host ("RDP enabled      : {0}; rdp-tcp listener: {1}" -f $s.RdpEnabled, $(if ($listener) { 'yes' } else { 'NO' }))
    Write-Host ("Wrapper folders  : {0}" -f $(if ($s.Dirs.Count) { $s.Dirs -join '; ' } else { 'none' }))
    Write-Host ("Loose files      : {0}" -f $(if ($s.Files.Count) { $s.Files -join '; ' } else { 'none' }))
    Write-Host ("Scheduled tasks  : {0}" -f $(if ($s.Tasks.Count) { ($s.Tasks | ForEach-Object { $_.TaskPath + $_.TaskName }) -join '; ' } else { 'none' }))
    Write-Host ("RDPWInst fw rules: {0}" -f $s.FirewallRules.Count)
    if ($svc.ProcessId) {
        $mods = @(Get-Process -Id $svc.ProcessId -Module -ErrorAction SilentlyContinue | Where-Object { $_.ModuleName -match '^(rdpwrap|TermWrap|Zydis)\.dll$' } | ForEach-Object { $_.FileName })
        Write-Host ("Loaded wrapper   : {0}" -f $(if ($mods.Count) { $mods -join '; ' } else { 'none' }))
    }
    Write-Host ''
}

function Restart-TermService {
    Write-Step 'Restarting TermService (all RDP sessions are dropped)...'
    $svc = Get-CimInstance Win32_Service -Filter "Name='TermService'"
    if ($svc.ProcessId) {
        $shared = @(Get-CimInstance Win32_Service -Filter "ProcessId=$($svc.ProcessId)" | Where-Object { $_.Name -ne 'TermService' })
        if ($shared.Count) { throw "TermService shares its process with: $($shared.Name -join ', '). Reboot instead." }
        # TermService usually refuses a normal stop, so end its dedicated svchost (what RDPWInst does too)
        Stop-Process -Id $svc.ProcessId -Force
        $deadline = (Get-Date).AddSeconds(30)
        while ((Get-Service TermService).Status -ne 'Stopped') {
            if ((Get-Date) -gt $deadline) { throw 'TermService did not stop within 30 s.' }
            Start-Sleep -Milliseconds 500
        }
    }
    Start-Service TermService
    (Get-Service TermService).WaitForStatus('Running', [TimeSpan]::FromSeconds(30))
    if ((Get-Service UmRdpService).Status -ne 'Running') { Start-Service UmRdpService -ErrorAction SilentlyContinue }
    Write-Ok 'TermService running.'
}

function Invoke-Clean {
    $s = Get-State
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backup = Join-Path $DataDir "backups\$stamp"
    New-Item -ItemType Directory -Force -Path $backup | Out-Null
    Write-Step "Backing up current state to $backup"
    & reg.exe export 'HKLM\SYSTEM\CurrentControlSet\Services\TermService' (Join-Path $backup 'TermService.reg') /y | Out-Null
    & reg.exe export 'HKLM\SYSTEM\CurrentControlSet\Services\UmRdpService' (Join-Path $backup 'UmRdpService.reg') /y | Out-Null
    & reg.exe export 'HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server' (Join-Path $backup 'Terminal Server.reg') /y | Out-Null
    foreach ($d in $s.Dirs)  { Copy-Item -LiteralPath $d -Destination (Join-Path $backup (Split-Path $d -Leaf)) -Recurse -Force }
    foreach ($f in $s.Files) { Copy-Item -LiteralPath $f -Destination (Join-Path $backup ((Split-Path (Split-Path $f) -Leaf) + '_' + (Split-Path $f -Leaf))) -Force }
    foreach ($t in $s.Tasks) { Export-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath | Out-File -Encoding unicode (Join-Path $backup ("task_" + ($t.TaskName -replace '[^\w.-]', '_') + '.xml')) }

    Write-Step 'Resetting service hooks to stock...'
    if (-not (Test-SamePath $s.TermServiceDll $Stock.TermService)) {
        Set-ItemProperty -Path $TermSvcParams -Name ServiceDll -Value $Stock.TermService -Type ExpandString
        Write-Ok "TermService ServiceDll: '$($s.TermServiceDll)' -> stock"
    }
    if (-not (Test-SamePath $s.UmRdpServiceDll $Stock.UmRdpService)) {
        Set-ItemProperty -Path $UmRdpParams -Name ServiceDll -Value $Stock.UmRdpService -Type ExpandString
        Write-Ok "UmRdpService ServiceDll: '$($s.UmRdpServiceDll)' -> stock"
    }
    if ($s.AudioEnumerator -and $s.AudioEnumerator -ine $Stock.Audio) {
        Set-ItemProperty -Path $RdpTcp -Name AudioEnumeratorDll -Value $Stock.Audio
        Write-Ok "AudioEnumeratorDll: '$($s.AudioEnumerator)' -> stock"
    }

    foreach ($t in $s.Tasks) {
        Unregister-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath -Confirm:$false
        Write-Ok "Removed scheduled task $($t.TaskPath)$($t.TaskName)"
    }

    # The wrapper DLL stays loaded until TermService restarts, so restart before deleting files
    Restart-TermService

    foreach ($d in $s.Dirs) {
        Remove-Item -LiteralPath $d -Recurse -Force
        Write-Ok "Removed $d"
    }
    foreach ($f in $s.Files) {
        Remove-Item -LiteralPath $f -Force
        Write-Ok "Removed $f"
    }
    # EndpWrap needs Zydis.dll next to it in System32/SysWOW64; remove it only if EndpWrap was there
    foreach ($dir in @($Sys32, $SysWow)) {
        if ($s.Files -contains (Join-Path $dir 'EndpWrap.dll') -and (Test-Path (Join-Path $dir 'Zydis.dll'))) {
            Copy-Item (Join-Path $dir 'Zydis.dll') (Join-Path $backup ((Split-Path $dir -Leaf) + '_Zydis.dll')) -Force
            Remove-Item (Join-Path $dir 'Zydis.dll') -Force
            Write-Ok "Removed $dir\Zydis.dll"
        }
    }

    if ($s.FirewallRules.Count) {
        $names = 'RemoteDesktop-UserMode-In-TCP', 'RemoteDesktop-UserMode-In-UDP'
        if ($s.RdpEnabled) {
            Get-NetFirewallRule -Name $names -ErrorAction SilentlyContinue | Where-Object { $_.Enabled -ne 'True' } | Enable-NetFirewallRule
        }
        $builtinOk = @(Get-NetFirewallRule -Name $names -ErrorAction SilentlyContinue | Where-Object { $_.Enabled -eq 'True' }).Count -eq 2
        if ($builtinOk -or -not $s.RdpEnabled) {
            $s.FirewallRules | Remove-NetFirewallRule
            Write-Ok "Removed $($s.FirewallRules.Count) RDPWInst 'Remote Desktop' firewall rule(s); Windows' built-in RDP rules are in place"
        } else {
            Write-Bad "Kept RDPWInst's 'Remote Desktop' firewall rules: Windows' built-in RDP rules are missing or disabled"
        }
    }

    if ($s.TermsrvSigned -ne 'Valid') {
        Write-Bad "termsrv.dll signature is '$($s.TermsrvSigned)': it may be patched on disk. Running SFC to restore it..."
        & "$Sys32\sfc.exe" /scanfile="$Sys32\termsrv.dll"
        $after = (Get-AuthenticodeSignature -FilePath (Join-Path $Sys32 'termsrv.dll')).Status
        if ($after -eq 'Valid') { Write-Ok 'termsrv.dll restored; reboot to load it.' } else { Write-Bad "termsrv.dll still '$after'. Run DISM /Online /Cleanup-Image /RestoreHealth, then SFC again." }
    }

    Write-Ok "Clean finished. Backup: $backup"
}

function Invoke-Install {
    if (-not $Source) {
        $repo = Split-Path $PSScriptRoot -Parent
        $Source = Join-Path $repo 'x64\Release'
        $zydis = Join-Path $repo 'zydis\msvc\bin\ReleaseX64\Zydis.dll'
    } else {
        $zydis = Join-Path $Source 'Zydis.dll'
    }
    $tw = Join-Path $Source 'TermWrap.dll'
    foreach ($f in @($tw, $zydis)) { if (-not (Test-Path -LiteralPath $f)) { throw "Missing $f. Build the solution first or pass -Source." } }

    Invoke-Clean

    Write-Step "Installing to $InstallDir"
    New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
    Copy-Item -LiteralPath $tw -Destination $InstallDir -Force
    Copy-Item -LiteralPath $zydis -Destination $InstallDir -Force
    Set-ItemProperty -Path $TermSvcParams -Name ServiceDll -Value $InstallDll -Type ExpandString
    Write-Ok "TermService ServiceDll -> $InstallDll"
    Restart-TermService

    $svc = Get-CimInstance Win32_Service -Filter "Name='TermService'"
    $loaded = @(Get-Process -Id $svc.ProcessId -Module | Where-Object { $_.ModuleName -ieq 'TermWrap.dll' })
    if ($loaded.Count) { Write-Ok 'TermWrap.dll is loaded in TermService.' } else { Write-Bad 'TermWrap.dll is NOT loaded in TermService. Check the System event log.' }
}

Assert-Admin
switch ($Action) {
    'Status'    { Show-Status }
    'Clean'     { Invoke-Clean; Show-Status }
    'Uninstall' { Invoke-Clean; Show-Status }
    'Install'   { Invoke-Install; Show-Status }
}
# Native tools (query.exe) leave a non-zero $LASTEXITCODE behind; errors above throw instead
exit 0
