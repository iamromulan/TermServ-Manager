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

Put `SetupMenu.cmd` (from the `setup` folder) in the same folder as the dlls, then double-click it. It asks for administrator rights and shows a menu:

```
1) Status
2) Install / repair
3) Settings
4) Uninstall
5) Update
6) Exit
```

Install first removes any earlier RDP Wrapper or TermWrap install (with a backup under `%ProgramData%\TermWrap\backups`), copies the dlls to "%ProgramFiles%\RDP Wrapper\" and restarts the Remote Desktop service, so no reboot is needed. If Remote Desktop does not come back, it puts the stock Windows service back by itself. On server and home editions it installs UmWrap and EndpWrap too (EndpWrap only from a static build, with the x86 `EndpWrap.dll` beside it on 64-bit Windows).

The folder may hold more than one architecture: the script takes `TermWrap.dll` when it is the right one for this Windows, and also knows the names `TermWrap-x64.dll`, `TermWrap-x86.dll`, `TermWrap-arm64.dll` and a folder per architecture (`x64\TermWrap.dll`). The same goes for UmWrap and EndpWrap.

`SetupMenu.cmd` is a cmd file and a PowerShell script in one, so its text can also be run straight from the internet (`irm <address of SetupMenu.cmd> | iex`). With no dlls beside it, it downloads `TermWrap.zip` and `TermWrap.zip.sha256` from the newest release of the repository named in the settings block at its top, checks the SHA-256 and installs from that. A project that ships TermWrap under its own name changes that block.

Every dll carries what it was built from: its product version is the release tag (for example `v0.7`) when it is a build of exactly that tag, and for any other build how far it is from the tag (`v0.7-12-gabcdef12`). Its file version string is the commit. The script shows that for the installed engine. Update asks GitHub for the releases of that same repository, and when the latest one is newer than what is installed it downloads it, checks the SHA-256 and lets that release's own `SetupMenu.cmd` install it, with the same parts as before (UmWrap, EndpWrap). Newer is decided by date, for every build: the latest release is newer when it was published after the installed build was made, and not otherwise. A pre-release is only offered to someone who is on a pre-release.

On Windows Home two things are missing that the other editions have, and the script supplies both. There is no firewall rule for Remote Desktop, so Install adds its own two (and Uninstall removes them). And there is no "Remote Desktop Users" group, so only administrators may sign in remotely: Settings, "Who may sign in over Remote Desktop" allows other accounts (on the other editions it puts them in that group).

Restarting the Remote Desktop service disconnects every Remote Desktop session (programs keep running), so run it from the console if you can.

The script works on x64, x86 and ARM64 Windows. For scripts, `SetupMenu.cmd -Action Status`, `-Action Install`, `-Action Update` and `-Action Uninstall` run without questions; `-Action CheckUpdate` only looks (exit code 2: an update is available) and needs no administrator rights; `-Action Update -Tag v1.2.3` installs that release whatever is installed now; `-Extras All` or `-Extras None` decides about UmWrap and EndpWrap whatever the edition.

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
