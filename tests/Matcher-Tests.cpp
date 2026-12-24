// Tests for the register-independent patches in TermWrap/Patch.cpp (x64).
//
// No real termsrv.dll uses registers the fixed byte strings do not cover, so these tests build
// the code shapes themselves, for every register combination, run the real patch function on
// them, and decode the result to check that it does what the patch is meant to do:
//
//   DefPolicy   the limit at [base+638h] is set to 100h, the register that holds it (when it is
//               set at all) is 100h too, a jnz became a jmp to the same target, a jz is gone,
//               and nothing outside the replaced instructions changed
//   Property    "shr reg, 0Bh / and reg, x" became "mov reg, 0"
//
// Build: cl /EHsc /std:c++17 /I<zydis include dirs> Matcher-Tests.cpp Zydis.lib advapi32.lib
#include "../TermWrap/Patch.cpp"
#include <stdio.h>

static BYTE* mem;
static BYTE before[512];
static ZydisDecoder dec;
static int passed, failed;

static const ZydisRegister R32[16] = { ZYDIS_REGISTER_EAX, ZYDIS_REGISTER_ECX, ZYDIS_REGISTER_EDX, ZYDIS_REGISTER_EBX, ZYDIS_REGISTER_ESP, ZYDIS_REGISTER_EBP, ZYDIS_REGISTER_ESI, ZYDIS_REGISTER_EDI,
	ZYDIS_REGISTER_R8D, ZYDIS_REGISTER_R9D, ZYDIS_REGISTER_R10D, ZYDIS_REGISTER_R11D, ZYDIS_REGISTER_R12D, ZYDIS_REGISTER_R13D, ZYDIS_REGISTER_R14D, ZYDIS_REGISTER_R15D };
static const ZydisRegister R64[16] = { ZYDIS_REGISTER_RAX, ZYDIS_REGISTER_RCX, ZYDIS_REGISTER_RDX, ZYDIS_REGISTER_RBX, ZYDIS_REGISTER_RSP, ZYDIS_REGISTER_RBP, ZYDIS_REGISTER_RSI, ZYDIS_REGISTER_RDI,
	ZYDIS_REGISTER_R8, ZYDIS_REGISTER_R9, ZYDIS_REGISTER_R10, ZYDIS_REGISTER_R11, ZYDIS_REGISTER_R12, ZYDIS_REGISTER_R13, ZYDIS_REGISTER_R14, ZYDIS_REGISTER_R15 };

static void fail(const char* test, int v, int b, const char* why)
{
	failed++;
	if (failed <= 25) printf("  FAIL %s value=%s base=%s: %s\n", test, ZydisRegisterGetString(R32[v]), ZydisRegisterGetString(R64[b]), why);
}

// ---- a tiny assembler for the shapes under test (its output is checked by decoding, below)
static size_t memOperand(BYTE* p, int reg, int base, DWORD disp)
{
	size_t n = 0;
	p[n++] = (BYTE)(0x80 | ((reg & 7) << 3) | (base & 7));
	if ((base & 7) == 4) p[n++] = 0x24;
	memcpy(p + n, &disp, 4);
	return n + 4;
}
static size_t opRegMem(BYTE* p, BYTE opcode, int reg, int base, DWORD disp)     // opcode r32, [base+disp] or the reverse
{
	size_t n = 0;
	BYTE rex = (BYTE)(0x40 | (reg >= 8 ? 4 : 0) | (base >= 8 ? 1 : 0));
	if (rex != 0x40) p[n++] = rex;
	p[n++] = opcode;
	return n + memOperand(p + n, reg, base, disp);
}
static size_t cmpRegReg(BYTE* p, int r1, int r2)                                 // cmp r1, r2
{
	size_t n = 0;
	BYTE rex = (BYTE)(0x40 | (r1 >= 8 ? 4 : 0) | (r2 >= 8 ? 1 : 0));
	if (rex != 0x40) p[n++] = rex;
	p[n++] = 0x3B;
	p[n++] = (BYTE)(0xC0 | ((r1 & 7) << 3) | (r2 & 7));
	return n;
}
static size_t jcc(BYTE* p, bool jz, bool nearForm, int rel)
{
	if (!nearForm) { p[0] = jz ? 0x74 : 0x75; p[1] = (BYTE)rel; return 2; }
	p[0] = 0x0F; p[1] = jz ? 0x84 : 0x85; memcpy(p + 2, &rel, 4); return 6;
}

static void resetPlan()
{
	planBase = (size_t)mem;
	planSize = 4096;
	planCount = 0;
	memset(&report, 0, sizeof(report));
}

// What the generic patch needs, to predict whether it fits
static size_t regFormLen(int v, int b) { return (v >= 8 ? 6 : 5) + 6 + ((v >= 8 || b >= 8) ? 1 : 0) + ((b & 7) == 4 ? 1 : 0); }
static size_t immFormLen(int b) { return 10 + (b >= 8 ? 1 : 0) + ((b & 7) == 4 ? 1 : 0); }

enum Shape { CMP_MEM_JNZ, CMP_MEM_JZ, CMP_REG_JNZ, CMP_REG_JZ };
static const char* const shapeNames[] = { "load; cmp [mem],reg; jnz", "cmp [mem],reg; jz", "load; load; cmp reg,reg; jnz", "load; load; cmp reg,reg; jz" };

static void defPolicyCase(Shape shape, bool nearJump, int v, int b)
{
	char name[96];
	sprintf_s(name, "%s (%s)", shapeNames[shape], nearJump ? "near" : "short");
	memset(mem, 0xCC, 512);
	size_t n = 0;
	mem[n++] = 0x48; mem[n++] = 0x83; mem[n++] = 0xEC; mem[n++] = 0x28;         // sub rsp, 28h
	size_t regionStart = 0, room = 0;
	bool startIsLoad = true;
	bool jz = shape == CMP_MEM_JZ || shape == CMP_REG_JZ;

	if (shape == CMP_MEM_JNZ || shape == CMP_MEM_JZ) {
		if (shape == CMP_MEM_JNZ) {
			regionStart = n;
			n += opRegMem(mem + n, 0x8B, v, b, 0x638);                           // mov value, [base+638h]
		}
		else {
			// the limit was loaded earlier; something unrelated sits in front of the compare
			mem[n++] = 0x33; mem[n++] = 0xD2;                                    // xor edx, edx
			regionStart = n;
			startIsLoad = false;
		}
		n += opRegMem(mem + n, 0x39, v, b, 0x63C);                               // cmp [base+63Ch], value
	}
	else {
		int c = 0;
		while (c == v || c == b || c == 4) c++;                                  // a third register for the count
		n += opRegMem(mem + n, 0x8B, c, b, 0x63C);                               // mov count, [base+63Ch]
		regionStart = n;
		n += opRegMem(mem + n, 0x8B, v, b, 0x638);                               // mov value, [base+638h]
		n += cmpRegReg(mem + n, c, v);                                           // cmp count, value
	}
	size_t jccAt = n;
	size_t jccLen = jcc(mem + n, jz, nearJump, 0x10);
	n += jccLen;
	size_t afterJcc = n;
	size_t jccTarget = afterJcc + 0x10;
	mem[n++] = 0x33; mem[n++] = 0xC0; mem[n++] = 0xC3;                           // xor eax, eax; ret
	mem[jccTarget] = 0xB0; mem[jccTarget + 1] = 0x01; mem[jccTarget + 2] = 0xC3; // mov al, 1; ret
	room = jccAt - regionStart + (jz ? jccLen : 0);
	memcpy(before, mem, 512);

	// The fixed strings cover these; they do not check how much room there is
	bool legacy = false;
	if (shape == CMP_MEM_JNZ || shape == CMP_MEM_JZ) legacy = v == 0 && (b == 1 || b == 7);
	else if (shape == CMP_REG_JNZ) legacy = b == 7 && v >= 8;                    // rdi, and the load is 7 bytes
	else legacy = v == 7 && b == 1;                                              // edi, rcx
	// The fixed strings assume a short jnz and a near jz; other forms go through the general code
	if (legacy && (jz ? !nearJump : nearJump)) legacy = false;

	bool expect = legacy || ((v != b) && (regFormLen(v, b) <= room || (startIsLoad && immFormLen(b) <= room)));

	resetPlan();
	DefPolicyPatch(&dec, 0, (size_t)mem);
	applyPlan();
	bool applied = report.patch[PATCH_DEF_POLICY].status == PATCH_APPLIED;
	if (applied != expect) { fail(name, v, b, expect ? "expected a patch, got none" : "expected no patch, got one"); return; }
	if (!applied) {
		if (memcmp(before, mem, 512)) { fail(name, v, b, "reported no patch but bytes changed"); return; }
		passed++;
		return;
	}

	// nothing outside the replaced instructions (and the jump opcode) may change
	size_t end = jz ? afterJcc : jccAt + (jccLen == 2 ? 1 : 2);
	for (size_t i = 0; i < 512; i++)
		if ((i < regionStart || i >= end) && mem[i] != before[i]) { fail(name, v, b, "a byte outside the replaced instructions changed"); return; }

	// decode the replacement
	ZydisDecodedInstruction ins;
	ZydisDecodedOperand ops[ZYDIS_MAX_OPERAND_COUNT];
	size_t at = regionStart, stop = jz ? afterJcc : jccAt;
	bool valueSet = false, stored = false;
	while (at < stop) {
		if (!ZYAN_SUCCESS(ZydisDecoderDecodeFull(&dec, mem + at, stop - at, &ins, ops))) { fail(name, v, b, "the replacement does not decode"); return; }
		if (ins.mnemonic == ZYDIS_MNEMONIC_NOP) { }
		else if (ins.mnemonic == ZYDIS_MNEMONIC_MOV && ops[0].type == ZYDIS_OPERAND_TYPE_REGISTER && ops[0].reg.value == R32[v] &&
			ops[1].type == ZYDIS_OPERAND_TYPE_IMMEDIATE && ops[1].imm.value.u == 0x100 && !valueSet && !stored) valueSet = true;
		else if (ins.mnemonic == ZYDIS_MNEMONIC_MOV && ops[0].type == ZYDIS_OPERAND_TYPE_MEMORY && ops[0].mem.base == R64[b] &&
			ops[0].mem.index == ZYDIS_REGISTER_NONE && ops[0].mem.disp.value == 0x638 && ops[0].size == 32 && !stored &&
			((ops[1].type == ZYDIS_OPERAND_TYPE_REGISTER && ops[1].reg.value == R32[v] && valueSet) ||
			 (ops[1].type == ZYDIS_OPERAND_TYPE_IMMEDIATE && ops[1].imm.value.u == 0x100 && !valueSet))) stored = true;
		else { fail(name, v, b, "an unexpected instruction is in the replacement"); return; }
		at += ins.length;
	}
	if (at != stop) { fail(name, v, b, "the replacement does not end on an instruction boundary"); return; }
	if (!stored) { fail(name, v, b, "the limit is not stored"); return; }
	if (!startIsLoad && !valueSet) { fail(name, v, b, "the register that holds the limit was not updated"); return; }

	if (!jz) {
		// the jnz must now be a jmp to the same place
		size_t j = jccAt;
		if (jccLen == 6) {
			if (mem[j] != 0x90) { fail(name, v, b, "near jnz: first byte is not a nop"); return; }
			j++;
		}
		if (!ZYAN_SUCCESS(ZydisDecoderDecodeFull(&dec, mem + j, afterJcc - j, &ins, ops)) || ins.mnemonic != ZYDIS_MNEMONIC_JMP ||
			j + ins.length != afterJcc || j + ins.length + (size_t)ops[0].imm.value.s != jccTarget) { fail(name, v, b, "the jnz is not a jmp to the same target"); return; }
	}
	passed++;
}

static void propertyCase(int r, bool andImm)
{
	const char* name = andImm ? "shr reg,0Bh; and reg,imm8" : "shr reg,0Bh; and reg,reg";
	memset(mem, 0xCC, 512);
	size_t n = 0;
	n += opRegMem(mem + n, 0x8B, r, 3, 0x1F00);                                  // mov reg, [rbx+1F00h]
	size_t at = n;
	if (r >= 8) mem[n++] = 0x41;
	mem[n++] = 0xC1; mem[n++] = (BYTE)(0xE8 | (r & 7)); mem[n++] = 0x0B;         // shr reg, 0Bh
	if (andImm) { if (r >= 8) mem[n++] = 0x41; mem[n++] = 0x83; mem[n++] = (BYTE)(0xE0 | (r & 7)); mem[n++] = 0x07; }
	else { if (r >= 8) mem[n++] = 0x44; mem[n++] = 0x23; mem[n++] = (BYTE)(0xC0 | ((r & 7) << 3) | 2); }   // and reg, edx
	size_t end = n;
	mem[n++] = 0xC3;
	memcpy(before, mem, 512);

	bool expect = r < 8;      // registers r8d..r15d are not covered (their instructions are longer)
	resetPlan();
	PropertyDevicePatch(&dec, 0, (size_t)mem);
	applyPlan();
	bool applied = report.patch[PATCH_PROPERTY_DEVICE].status == PATCH_APPLIED;
	if (report.patch[PATCH_PROPERTY_DEVICE].status == PATCH_SKIPPED) { passed++; return; }   // fDisablePNPRedir = 1 on this machine
	if (applied != expect) { fail(name, r, 3, expect ? "expected a patch, got none" : "expected no patch, got one"); return; }
	if (!applied) { if (memcmp(before, mem, 512)) fail(name, r, 3, "reported no patch but bytes changed"); else passed++; return; }
	for (size_t i = 0; i < 512; i++)
		if ((i < at || i >= end) && mem[i] != before[i]) { fail(name, r, 3, "a byte outside the replaced instructions changed"); return; }
	ZydisDecodedInstruction ins;
	ZydisDecodedOperand ops[ZYDIS_MAX_OPERAND_COUNT];
	if (!ZYAN_SUCCESS(ZydisDecoderDecodeFull(&dec, mem + at, end - at, &ins, ops)) || ins.mnemonic != ZYDIS_MNEMONIC_MOV ||
		ops[0].type != ZYDIS_OPERAND_TYPE_REGISTER || ops[0].reg.value != R32[r] ||
		ops[1].type != ZYDIS_OPERAND_TYPE_IMMEDIATE || ops[1].imm.value.u != 0) { fail(name, r, 3, "not mov reg, 0"); return; }
	for (size_t i = at + ins.length; i < end; i++) if (mem[i] != 0x90) { fail(name, r, 3, "padding is not nops"); return; }
	passed++;
}

int main()
{
	mem = (BYTE*)VirtualAlloc(NULL, 4096, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
	if (!mem) return 2;
	ZydisDecoderInit(&dec, ZYDIS_MACHINE_MODE_LONG_64, ZYDIS_STACK_WIDTH_64);

	for (int shape = CMP_MEM_JNZ; shape <= CMP_REG_JZ; shape++)
		for (int nearJump = 0; nearJump <= 1; nearJump++)
			for (int v = 0; v < 16; v++)
				for (int b = 0; b < 16; b++)
					defPolicyCase((Shape)shape, nearJump != 0, v, b);
	int defPolicy = passed + failed;
	for (int r = 0; r < 16; r++) {
		propertyCase(r, true);
		propertyCase(r, false);
	}
	printf("DefPolicy cases: %d, PropertyDevice cases: %d\n", defPolicy, passed + failed - defPolicy);
	printf("%d passed, %d failed\n", passed, failed);
	return failed ? 1 : 0;
}
