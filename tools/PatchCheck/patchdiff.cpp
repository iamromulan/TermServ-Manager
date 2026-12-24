// patchdiff: show exactly which bytes a wrapper's patch() changes in a DLL.
//
// It maps the DLL without running it (DONT_RESOLVE_DLL_REFERENCES), takes a snapshot, calls the
// same patch() the wrapper uses, and prints every changed region with the old and new bytes.
// Nothing outside this process is touched, so it is safe on a live server.
//
// Build one exe per wrapper by compiling this file together with that wrapper's Patch.cpp
// (tests\Patch-Regression.ps1 does it). Usage: patchdiff_TermWrap.exe C:\path\to\termsrv.dll
//
// This is the seed of the PatchCheck tool.
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

extern void patch(HMODULE hMod);

// patch() reports through OutputDebugStringA; print those messages
static LONG NTAPI Veh(PEXCEPTION_POINTERS e)
{
	auto r = e->ExceptionRecord;
	if (r->ExceptionCode == DBG_PRINTEXCEPTION_C && r->NumberParameters >= 2) {
		fprintf(stderr, "  [dbg] %s", (char*)r->ExceptionInformation[1]);
		return EXCEPTION_CONTINUE_EXECUTION;
	}
	return EXCEPTION_CONTINUE_SEARCH;
}

int main(int argc, char** argv)
{
	if (argc < 2) {
		printf("usage: %s <dll>\n", argv[0]);
		return 2;
	}
	HMODULE h = LoadLibraryExA(argv[1], NULL, DONT_RESOLVE_DLL_REFERENCES);
	if (!h) {
		printf("load failed %lu\n", GetLastError());
		return 1;
	}
	size_t base = (size_t)h;
	auto nt = (PIMAGE_NT_HEADERS)(base + ((PIMAGE_DOS_HEADER)h)->e_lfanew);
	size_t size = nt->OptionalHeader.SizeOfImage;
	unsigned char* snap = (unsigned char*)calloc(size, 1);
	unsigned char* ok = (unsigned char*)calloc(size, 1);
	if (!snap || !ok) return 1;
	for (size_t p = 0; p < size;) {
		MEMORY_BASIC_INFORMATION mbi;
		if (!VirtualQuery((void*)(base + p), &mbi, sizeof mbi)) break;
		size_t n = mbi.RegionSize;
		if (p + n > size) n = size - p;
		if (mbi.State == MEM_COMMIT && !(mbi.Protect & (PAGE_NOACCESS | PAGE_GUARD))) {
			memcpy(snap + p, (void*)(base + p), n);
			memset(ok + p, 1, n);
		}
		p += n;
	}

	AddVectoredExceptionHandler(TRUE, Veh);
	patch(h);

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
	return 0;
}
