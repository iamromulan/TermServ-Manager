# TermServ Manager

**Unofficial** multi-session RDP for Windows 10/11, built on [llccd/TermWrap](https://github.com/llccd/TermWrap). It patches `termsrv.dll` in memory at runtime, with no ini file and no offset tables, and is growing into a background service with a single GUI and a tray app.

> Not affiliated with or endorsed by Microsoft. "Windows" and "Remote Desktop" are Microsoft trademarks. Allowing several concurrent RDP sessions on a client edition of Windows may not be permitted by your Windows licence. Check your own licensing before you deploy this.

## Project status

**Early.** Today the code is [TermWrap v0.7](https://github.com/llccd/TermWrap/releases/tag/v0.7) (upstream `master` at `34029fc`), imported with its full history, plus the first TermServ Manager changes: safer patching and a setup script. TermServ Manager has no release of its own yet, so for now you build it yourself and install it with the setup menu: see [Install](#install).

| Area | Status |
|---|---|
| Engine: runtime patch search in `termsrv.dll` (TermWrap) | ✅ Imported from upstream |
| UmWrap (camera/USB redirection) and EndpWrap (audio recording redirection) | ✅ Imported from upstream |
| Graceful failure: a missing pattern or a fault while patching leaves TermService running stock instead of crashing it | ✅ In, for TermWrap, UmWrap and EndpWrap (kept on the `core-only` branch, which is upstream `master` plus only these core fixes) |
| Setup menu: double-click `setup/TermServ-Setup.cmd` (Status / Install or repair / Settings / Uninstall). Every install starts from stock, a failed install goes back to stock by itself, and it never turns RDP off. The script itself, `setup/TermWrap-Setup.ps1`, is written so upstream TermWrap can use it too | ✅ Working (tested on Windows 11 24H2-based build 26100.10248) |
| Zydis linked statically, so no Visual C++ Redistributable is needed | 🔲 Planned |
| Report which patches were found and which were skipped | 🔲 Planned |
| Windows service: health checks, repair of the `ServiceDll` setting, Event Log | 🔲 Planned |
| One GUI with a tray icon: status, sessions, settings, logs, install and uninstall | 🔲 Planned |
| Compatibility status for released and Insider Windows builds, checked on a schedule | ✅ Running (see [Compatibility](#compatibility)) |
| Pre-reboot check: test a `termsrv.dll` that Windows Update has staged before it goes live | 🔲 Planned |
| CI: every push builds x64 and Win32 (default and static), runs the setup tests and a patch regression test against known `termsrv.dll` builds downloaded from Microsoft | ✅ Running (`.github/workflows/build.yml`) |
| GitHub releases | 🔲 Planned |
| Installer and self-update from this repo's releases | 🔲 Planned |

## Compatibility

[![Compatibility check](https://github.com/iamromulan/TermServ-Manager/actions/workflows/compatibility.yml/badge.svg)](https://github.com/iamromulan/TermServ-Manager/actions/workflows/compatibility.yml)
[![Build and test](https://github.com/iamromulan/TermServ-Manager/actions/workflows/build.yml/badge.svg)](https://github.com/iamromulan/TermServ-Manager/actions/workflows/build.yml)

<!-- compatibility:start -->
| Channel | Status |
|---|---|
| Released Windows 10 and 11 | ✅ 8 of 8 checked builds: all patches found |
| Insider Preview | ✅ 3 of 3 checked builds: all patches found. 5 more could not be checked |

Details per build: [COMPATIBILITY.md](COMPATIBILITY.md). This table is updated by a scheduled check; "found" means the patch search succeeded on that build's `termsrv.dll`, not that it was tested live.
<!-- compatibility:end -->

## Goals

- **Self-contained.** No ini file, no offset downloads, no symbol servers and no third-party download sites. Everything is built from source in this repo, and it needs nothing beyond what ships with Windows.
- **One app.** A Windows service that keeps multi-session working, plus a single GUI and tray icon to install it, watch it and configure it.
- **Fails loudly.** If a Windows update changes `termsrv.dll` in a way the engine can't handle, say so clearly, ideally before the reboot.

## Install

There are no downloads yet. Build the DLLs first ([Building](#building)), then:

1. Sign in at the computer itself if you can (the console, not a Remote Desktop session).
2. Double-click `setup\TermServ-Setup.cmd`. It asks for administrator rights and shows a menu:

   ```
   1) Status
   2) Install / repair
   3) Settings
   4) Uninstall
   5) Exit
   ```

3. Choose **2**. It asks you to type `YES`, because the Remote Desktop service restarts and every Remote Desktop session is disconnected for about half a minute. Programs in those sessions keep running.

What Install does:

- Removes any earlier RDP Wrapper, TermWrap or TermServ Manager install first, with a backup in `%ProgramData%\TermServ Manager\backups`.
- Copies the DLLs to `%ProgramFiles%\TermServ Manager` and points the Remote Desktop service at them. No reboot.
- Checks that the engine is loaded and that Remote Desktop is listening. If not, it puts the stock Windows service back by itself, so a failed install leaves normal single-session Remote Desktop, not a dead one.

**Uninstall** (option 4) goes back to stock Windows. It never turns Remote Desktop off.

**Settings** (option 3) switches Remote Desktop, one session per user, Network Level Authentication and device redirection on or off. Settings controlled by Group Policy are shown as locked.

From a script, the same actions run without questions:

```
powershell -ExecutionPolicy Bypass -File setup\TermServ-Setup.ps1 -Action Status
powershell -ExecutionPolicy Bypass -File setup\TermServ-Setup.ps1 -Action Install
powershell -ExecutionPolicy Bypass -File setup\TermServ-Setup.ps1 -Action Uninstall
```

Good to know:

- 64-bit Windows 10 and 11 only (x64; ARM64 is experimental).
- After a Windows update, run option 1 and check that the engine is still loaded and Remote Desktop is listening.
- Antivirus products sometimes flag Remote Desktop wrappers. If one removes `TermWrap.dll`, the Remote Desktop service cannot start: sign in at the console and run Uninstall to get stock Remote Desktop back.
- Using more than one session at a time on Windows 10 or 11 is outside Microsoft's licence terms. That is your decision to make.

## What's in the repo

| Path | What it is |
|---|---|
| `TermWrap/` | The main wrapper DLL loaded by TermService (x86/x64). It finds and applies the `termsrv.dll` patches at runtime. |
| `TermWrapARM64/` | Experimental ARM64 build of the wrapper. |
| `UmWrap/` | Wrapper for `UmRdpService` that turns on camera and USB redirection on Home and Server editions (x64). |
| `EndpWrap/` | Wrapper for `rdpendp.dll` that turns on audio recording redirection on Home and Server editions. |
| `TermWrapTest/`, `UmWrapTest/` | Test harnesses. |
| `zydis/` | [Zydis](https://github.com/zyantific/zydis) disassembler (git submodule). |
| `setup/` | The setup menu: `TermServ-Setup.cmd` and `.ps1` (TermServ Manager's names), on top of `TermWrap-Setup.ps1` (the script shared with upstream TermWrap). |
| `tests/` | `Setup-Tests.ps1` (setup script, with the registry and service calls mocked) and `Patch-Regression.ps1` (patched bytes against the known builds listed in `tests/corpus`). Both are safe to run anywhere. |
| `Static.props` | Settings for the optional static build. |
| `tools/Compatibility/` | The scheduled compatibility check that writes `COMPATIBILITY.md` and the table above. |
| `tools/PatchCheck/` | `patchdiff`: shows exactly which bytes a wrapper changes in a DLL, without touching the running system. |

## Building

Requires Visual Studio 2022 (toolset v143) with the *Desktop development with C++* workload.

```
git clone --recursive https://github.com/iamromulan/TermServ-Manager.git
```

From an *x64 Native Tools Command Prompt for VS 2022*, in the repo folder:

```
msbuild zydis\msvc\Zydis.sln /p:Configuration="Release MD DLL" /p:Platform=X64
msbuild TermWrap.sln /p:Configuration=Release /p:Platform=x64
```

That is upstream TermWrap's normal build: `x64\Release\TermWrap.dll`, which needs `Zydis.dll` (from `zydis\msvc\bin\ReleaseX64`) and the Visual C++ Redistributable.

**Recommended: the static build.** Run these two as well. The result in `x64\ReleaseStatic\` has Zydis and the C runtime built in, so it is one DLL with nothing else to install:

```
msbuild zydis\msvc\zydis\Zydis.vcxproj /p:Configuration="Release MT" /p:Platform=x64 /p:OutDir=..\bin\ReleaseX64MT\
msbuild TermWrap.sln /p:Configuration=Release /p:Platform=x64 /p:StaticZydis=true
```

The setup menu uses the static build when it exists, and the normal one otherwise. You can also do both builds from Visual Studio: **Release MD DLL** in `zydis\msvc\Zydis.sln`, then **Release** in `TermWrap.sln`.

## Credits

TermServ Manager stands on the work of many people:

- **[llccd](https://github.com/llccd)**: author of [TermWrap](https://github.com/llccd/TermWrap), the engine this project is built on, and of [RDPWrapOffsetFinder](https://github.com/llccd/RDPWrapOffsetFinder), whose offset-search approach TermWrap builds in. Without TermWrap this project would not exist.
- **TermWrap contributors**: [Black-Seraph](https://github.com/Black-Seraph) (also of [DuoStream](https://github.com/DuoStream/Duo)) and bobo.
- **[Zydis](https://github.com/zyantific/zydis) / [Zycore](https://github.com/zyantific/zycore-c)** by Florian Bernd and Joel Höner ([zyantific](https://github.com/zyantific)): the x86/x64 disassembler TermWrap uses to locate patch points. MIT licensed.
- **[Stas'M / binarymaster](https://github.com/stascorp/rdpwrap)**: creator of the original **RDP Wrapper Library**, which started it all. Thanks also to **Fusix** for its C++ port.
- **[asmtron](https://github.com/asmtron/rdpwrap)**: kept RDP Wrapper alive for years with ini updates, autoupdate and autogeneration.
- **[sebaxakerhtc](https://github.com/sebaxakerhtc/rdpwrap.ini)**, **affinityv** and the community who maintain `rdpwrap.ini` offsets for every new Windows build.

## License

[MIT](LICENSE), the same as TermWrap. Zydis and Zycore keep their own MIT licences in their submodules.
