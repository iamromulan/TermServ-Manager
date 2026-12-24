# TermServ Manager

**Unofficial** multi-session RDP for Windows 10/11, built on [llccd/TermWrap](https://github.com/llccd/TermWrap). It patches `termsrv.dll` in memory at runtime, with no ini file and no offset tables, and is growing into a background service with a single GUI and a tray app.

> Not affiliated with or endorsed by Microsoft. "Windows" and "Remote Desktop" are Microsoft trademarks. Allowing several concurrent RDP sessions on a client edition of Windows may not be permitted by your Windows licence. Check your own licensing before you deploy this.

## Project status

**Early.** Today the code is [TermWrap v0.7](https://github.com/llccd/TermWrap/releases/tag/v0.7) (upstream `master` at `34029fc`), imported with its full history, plus the first TermServ Manager changes: safer patching and a setup script. TermServ Manager has no release of its own yet. Until it does, use [TermWrap's releases](https://github.com/llccd/TermWrap/releases) and the install steps in its README.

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
| Pre-reboot check: test a `termsrv.dll` that Windows Update has staged before it goes live | 🔲 Planned |
| CI builds and GitHub releases | 🔲 Planned |
| Installer and self-update from this repo's releases | 🔲 Planned |

## Goals

- **Self-contained.** No ini file, no offset downloads, no symbol servers and no third-party download sites. Everything is built from source in this repo, and it needs nothing beyond what ships with Windows.
- **One app.** A Windows service that keeps multi-session working, plus a single GUI and tray icon to install it, watch it and configure it.
- **Fails loudly.** If a Windows update changes `termsrv.dll` in a way the engine can't handle, say so clearly, ideally before the reboot.

## What's in the repo

| Path | What it is |
|---|---|
| `TermWrap/` | The main wrapper DLL loaded by TermService (x86/x64). It finds and applies the `termsrv.dll` patches at runtime. |
| `TermWrapARM64/` | Experimental ARM64 build of the wrapper. |
| `UmWrap/` | Wrapper for `UmRdpService` that turns on camera and USB redirection on Home and Server editions (x64). |
| `EndpWrap/` | Wrapper for `rdpendp.dll` that turns on audio recording redirection on Home and Server editions. |
| `TermWrapTest/`, `UmWrapTest/` | Test harnesses. |
| `zydis/` | [Zydis](https://github.com/zyantific/zydis) disassembler (git submodule). |

## Building

Requires Visual Studio 2022 (toolset v143) with the *Desktop development with C++* workload.

```
git clone --recursive https://github.com/iamromulan/TermServ-Manager.git
```

1. Build Zydis first: open `zydis\msvc\Zydis.sln` and build the **Release MD DLL** configuration for each architecture you need.
2. Open `TermWrap.sln` and build **Release** for x64 (and Win32 or ARM64 if needed).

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
