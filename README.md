# TermWrap

My rewrite of [rdpwrap](https://github.com/stascorp/rdpwrap)

## Compared to original rdpwrap

1. Integrated [RDPWrapOffsetFinder](https://github.com/llccd/RDPWrapOffsetFinder), patch offsets are automatically searched, and will survive after installing updates

2. Improved SingleUserPatch which patches all two possible locations

3. Enabled camera and USB redirection for all SKUs by additional wrap of UmRdpService

4. Enabled audio recording redirection for all SKUs by additional wrap of rdpendp.dll

5. ARM64 support, including UmWrap and EndpWrap

## Usage

### Install with the setup script

Put `TermWrap-Setup.cmd` and `TermWrap-Setup.ps1` (from the `setup` folder) in the same folder as the dlls for your architecture, then double-click `TermWrap-Setup.cmd`. It asks for administrator rights and shows a menu:

```
1) Status
2) Install / repair
3) Settings
4) Uninstall
5) Exit
```

Install first removes any earlier RDP Wrapper or TermWrap install (with a backup under `%ProgramData%\TermWrap\backups`), copies the dlls to "%ProgramFiles%\RDP Wrapper\" and restarts the Remote Desktop service, so no reboot is needed. If Remote Desktop does not come back, it puts the stock Windows service back by itself. On server and home editions it offers to install UmWrap too.

Restarting the Remote Desktop service disconnects every Remote Desktop session (programs keep running), so run it from the console if you can.

The script supports 64-bit Windows only (x64 and ARM64) and does not install EndpWrap. For scripts, `-Action Status`, `-Action Install` and `-Action Uninstall` run without questions.

### Install manually

First, ensure [Visual C++ v14 Redistributable](https://learn.microsoft.com/en-us/cpp/windows/latest-supported-vc-redist) is installed (not needed for a static build, see below)

Copy the dlls for your architecture to "%ProgramFiles%\RDP Wrapper\" and merge "Install_termwrap_umwrap.reg" or "Install_termwrap_only.reg", then reboot system

UmWrap is only needed on server and home editions, Professional/Enterprise editions already has the features enabled. It is built for x64, x86 (Windows 10 1809 and later) and ARM64

### What TermWrap did

Each time the Remote Desktop service starts, TermWrap writes a report to the Windows Application event log (source `TermWrap`): event 1 when every patch was applied, event 2 when some were not found (with the reason for each), event 3 when the search failed and `termsrv.dll` was left unpatched. The setup script shows the same report under Status.

UmWrap writes to the same source each time UmRdpService starts: event 11 when both changes were made, 12 when one was not, 13 when its search failed. EndpWrap is loaded into every application that uses remote audio, so it only writes when its patch failed (event 22, or 23 when its search failed), once per logon session.

### Uninstall

With the setup script: choose Uninstall. It goes back to stock Windows and leaves Remote Desktop turned on.

Manually: merge "Revert_to_default.reg" and reboot system, then delete files in "%ProgramFiles%\RDP Wrapper\"

### Build without Zydis.dll

```
msbuild TermWrap.sln /p:Configuration=Release /p:Platform=x64 /p:StaticZydis=true
```

This links Zydis and the C runtime into the dlls (output in `x64\ReleaseStatic\`), so neither `Zydis.dll` nor the Visual C++ Redistributable is needed. Do the normal build first, then build the static Zydis library; the commands are at the top of `Static.props`. The default Release build is not changed.

The ARM64 projects take the same switch. They do not use Zydis, so for them it only links the C runtime in (output in `ARM64\ReleaseStatic\`).

### Enable USB redirection

To enable remote desktop USB redirection, additional group policy settings are required:

`Computer Configuration\Administrative Templates\System\Device Installation\Allow remote access to the Plug and Play interface` -> Enabled

`Computer Configuration\Administrative Templates\Windows Components\Remote Desktop Services\Remote Desktop Session Host\Device and Resource Redirection\Do not allow supported Plug and Play device redirection` -> Disabled

`Computer Configuration\Administrative Templates\Windows Components\Remote Desktop Services\Remote Desktop Connection Client\RemoteFX USB Device Redirection\Allow RDP redirection of other supported RemoteFX USB devices from this computer` -> Enabled

### Notes on audio recording redirection

Just like UmWrap, EndpWrap is only needed on server and home editions. It gets loaded in all applications that play/record remote audio, and may cause some tricky applications to stuck or crash.

To enable audio recording redirection, both the x64 `EndpWrap.dll` and `Zydis.dll` need to be copied to the system32 folder. The x86 `EndpWrap.dll` and `Zydis.dll` also need to be copied to the syswow64 folder. After that, change the following registry entry from `rdpendp.dll` to `EndpWrap.dll`:

`HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp\AudioEnumeratorDll`

On ARM64 Windows the system32 folder serves both ARM64 and x64 applications, so the `EndpWrap.dll` for it is an ARM64X file that loads into both. Build the `EndpWrapARM64` project for the ARM64EC platform (it builds the ARM64 half too); the result is `ARM64EC\Release\EndpWrap.dll`. It needs no `Zydis.dll`. The x86 `EndpWrap.dll` goes to the syswow64 folder as above.
