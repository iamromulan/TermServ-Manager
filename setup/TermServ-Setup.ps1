<#
.SYNOPSIS
    TermServ Manager setup. Run it with no arguments (or double-click TermServ-Setup.cmd) for the menu.

.DESCRIPTION
    A thin wrapper: it runs TermWrap-Setup.ps1 (the script shared with upstream TermWrap) with
    TermServ Manager's own name and install folder, %ProgramFiles%\TermServ-Manager.
    See TermWrap-Setup.ps1 for what each action does.

.PARAMETER Action
    Menu (default) | Status | Install | Uninstall | Settings. Clean is the old name of Uninstall.

.PARAMETER Source
    Folder with TermWrap.dll and Zydis.dll. Default: next to the script, or the repo's build output.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\TermServ-Setup.ps1
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\TermServ-Setup.ps1 -Action Status
#>
[CmdletBinding()]
param(
    [ValidateSet('Menu', 'Status', 'Install', 'Uninstall', 'Clean', 'Settings')]
    [string]$Action = 'Menu',
    [string]$Source,
    [switch]$WithUmWrap
)

# The product is "TermServ Manager"; its folders use a hyphen instead of the space
$name = 'TermServ Manager'
$folder = 'TermServ-Manager'
$forward = @{
    Action      = $Action
    ProductName = $name
    InstallDir  = (Join-Path $env:ProgramFiles $folder)
    DataDir     = (Join-Path $env:ProgramData $folder)
}
if ($Source) { $forward.Source = $Source }
if ($WithUmWrap) { $forward.WithUmWrap = $true }

& (Join-Path $PSScriptRoot 'TermWrap-Setup.ps1') @forward
exit $LASTEXITCODE
