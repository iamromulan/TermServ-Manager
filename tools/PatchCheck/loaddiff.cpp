// loaddiff: load a wrapper dll the way Windows does and show what it changed in its target.
//
// patchdiff links a wrapper's patch() into the test program. This tool tests the built dll
// itself: it loads the target (for example rdpendp.dll) normally, takes a snapshot, then loads
// the wrapper with LoadLibrary, so the wrapper's own DllMain does the patching, and prints every
// changed region. It also checks that the wrapper exports the given functions.
//
// It answers "does this dll load into this kind of process, and does its patch land there":
// build it for each architecture the wrapper must serve (ARM64, x64, x86) and run each one.
// Nothing outside this process is touched.
//
// Usage: loaddiff.exe <target dll in System32> <wrapper dll path> [export ...]
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int wmain(int argc, wchar_t** argv)
{
	if (argc < 3) {
		printf("usage: loaddiff <target dll in System32> <wrapper dll path> [export ...]\n");
		return 2;
	}
#if defined(_M_ARM64EC)
	const char* arch = "ARM64EC";
#elif defined(_M_ARM64)
	const char* arch = "ARM64";
#elif defined(_M_X64)
	const char* arch = "x64";
#else
	const char* arch = "x86";
#endif
	printf("  process: %s\n", arch);

	HMODULE target = LoadLibraryExW(argv[1], NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
	if (!target) {
		printf("  target did not load: error %lu\n", GetLastError());
		return 1;
	}
	size_t base = (size_t)target;
	auto nt = (PIMAGE_NT_HEADERS)(base + ((PIMAGE_DOS_HEADER)target)->e_lfanew);
	size_t size = nt->OptionalHeader.SizeOfImage;
	printf("  target machine as loaded: %04X\n", nt->FileHeader.Machine);

	// Only the code and read-only data are compared: the writable data of a really loaded dll
	// changes by itself.
	unsigned char* snap = (unsigned char*)calloc(size, 1);
	unsigned char* ok = (unsigned char*)calloc(size, 1);
	if (!snap || !ok) return 1;
	for (size_t p = 0; p < size;) {
		MEMORY_BASIC_INFORMATION mbi;
		if (!VirtualQuery((void*)(base + p), &mbi, sizeof mbi)) break;
		size_t n = mbi.RegionSize - ((base + p) - (size_t)mbi.BaseAddress);
		if (p + n > size) n = size - p;
		DWORD prot = mbi.Protect & 0xFF;
		if (mbi.State == MEM_COMMIT && (prot == PAGE_EXECUTE_READ || prot == PAGE_READONLY)) {
			memcpy(snap + p, (void*)(base + p), n);
			memset(ok + p, 1, n);
		}
		p += n;
	}

	// the wrapper may have a dll of its own beside it (Zydis.dll in the default build)
	HMODULE wrapper = LoadLibraryExW(argv[2], NULL, LOAD_WITH_ALTERED_SEARCH_PATH);
	if (!wrapper) {
		printf("  wrapper did not load: error %lu\n", GetLastError());
		return 1;
	}
	printf("  wrapper loaded\n");

	int missing = 0;
	for (int i = 3; i < argc; i++) {
		char name[128];
		WideCharToMultiByte(CP_ACP, 0, argv[i], -1, name, sizeof name, NULL, NULL);
		if (!GetProcAddress(wrapper, name)) {
			printf("  export missing: %s\n", name);
			missing++;
		}
	}

	int changes = 0;
	for (size_t i = 0; i < size;) {
		if (ok[i] && snap[i] != ((unsigned char*)base)[i]) {
			size_t j = i;
			while (j < size && ok[j] && snap[j] != ((unsigned char*)base)[j]) j++;
			printf("  RVA 0x%05zX len %2zu  old:", i, j - i);
			for (size_t k = i; k < j; k++) printf(" %02X", snap[k]);
			printf("  new:");
			for (size_t k = i; k < j; k++) printf(" %02X", ((unsigned char*)base)[k]);
			printf("\n");
			changes++;
			i = j;
		}
		else i++;
	}
	printf("  %d patched region(s)\n", changes);
	return missing ? 3 : 0;
}
