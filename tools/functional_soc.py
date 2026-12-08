#!/usr/bin/env python3
"""Run the existing Doom ELF on pinned Unicorn, independently of RTL."""
import argparse
import hashlib
import json
from pathlib import Path
import struct
import sys
import time

from elf_to_mem import elf_image

ROOT = Path(__file__).resolve().parents[1]
RAM_BASE, RAM_SIZE = 0x80000000, 16 * 1024 * 1024
ASSET_BASE, ASSET_SIZE = 0x60000000, 64 * 1024 * 1024
FB_BASE, FB_STRIDE = 0x20000000, 65536
PIXELS = 320 * 200


def elf_metadata(elf, image):
    """Find gametic and hash the allocated file-backed image (objcopy binary)."""
    shoff = struct.unpack_from("<I", elf, 32)[0]
    shsize, shnum = struct.unpack_from("<HH", elf, 46)
    if shsize != 40 or not shnum or shoff + shnum * shsize > len(elf):
        raise ValueError("expected ELF32 section headers for gametic metadata")
    sections = [struct.unpack_from("<10I", elf, shoff + i * shsize)
                for i in range(shnum)]
    binary_end = 0
    gametic = None
    for section in sections:
        _, kind, flags, address, offset, size, link, _, _, entry_size = section
        if flags & 2 and kind != 8 and size:
            if not RAM_BASE <= address < address + size <= RAM_BASE + len(image):
                raise ValueError("allocated ELF section outside loaded RAM image")
            if (offset + size > len(elf) or
                    image[address - RAM_BASE:address - RAM_BASE + size] != elf[offset:offset + size]):
                raise ValueError("allocated ELF section differs from PT_LOAD image")
            binary_end = max(binary_end, address + size - RAM_BASE)
        if kind != 2:
            continue
        if entry_size != 16 or size % 16 or offset + size > len(elf) or link >= shnum:
            raise ValueError("invalid ELF symbol table")
        strings = sections[link]
        if strings[1] != 3 or strings[4] + strings[5] > len(elf):
            raise ValueError("invalid ELF symbol string table")
        names = elf[strings[4]:strings[4] + strings[5]]
        for pos in range(offset, offset + size, 16):
            name, value, symbol_size, info, other, index = struct.unpack_from("<IIIBBH", elf, pos)
            end = names.find(b"\0", name)
            if name >= len(names) or end < 0:
                raise ValueError("invalid ELF symbol name")
            if names[name:end] == b"gametic" and index:
                if (symbol_size != 4 or (info & 15) != 1 or value % 4 or
                        not RAM_BASE <= value <= RAM_BASE + len(image) - 4):
                    raise ValueError("gametic must be a loaded, aligned 32-bit object")
                if gametic is not None and gametic != value:
                    raise ValueError("conflicting gametic symbols")
                gametic = value
    if gametic is None or not binary_end:
        raise ValueError("ELF must contain a defined gametic symbol and allocated image")
    return gametic, hashlib.sha256(image[:binary_end]).hexdigest()


def elf_symbols(elf):
    shoff = struct.unpack_from("<I", elf, 32)[0]
    shsize, shnum = struct.unpack_from("<HH", elf, 46)
    symbols = {}
    for index in range(shnum):
        section = struct.unpack_from("<10I", elf, shoff + index * shsize)
        if section[1] != 2 or section[9] != 16 or section[5] % 16:
            continue
        strings = struct.unpack_from("<10I", elf, shoff + section[6] * shsize)
        names = elf[strings[4]:strings[4] + strings[5]]
        for offset in range(section[4], section[4] + section[5], 16):
            name, value, _, _, _, section_index = struct.unpack_from("<IIIBBH", elf, offset)
            if name >= len(names):
                continue
            end = names.find(b"\0", name)
            if end >= 0 and section_index:
                symbols[names[name:end].decode("ascii", errors="replace")] = value
    return symbols


def stack_pointer_write_sites(elf):
    """Return executable RV32 instruction addresses with rd=x2."""
    phoff = struct.unpack_from("<I", elf, 28)[0]
    phsize, phnum = struct.unpack_from("<HH", elf, 42)
    writers = {0x03, 0x13, 0x17, 0x33, 0x37, 0x67, 0x6F, 0x73}
    sites = set()
    for index in range(phnum):
        ptype, offset, vaddr, _, filesz, _, flags, _ = struct.unpack_from(
            "<IIIIIIII", elf, phoff + index * phsize)
        if ptype != 1 or not flags & 1:
            continue
        for position in range(offset, offset + filesz - 3, 4):
            instruction = struct.unpack_from("<I", elf, position)[0]
            if (instruction & 0x7F) in writers and ((instruction >> 7) & 31) == 2:
                sites.add(vaddr + position - offset)
    return sites


def rtl_indexed_pixels(data):
    """Recover 320x200 indices from the fixed-palette 640x480 RTL scanout."""
    from verify_frame import parse_ppm
    raster = parse_ppm(data)
    row_bytes = 640 * 3
    if any(raster[:40 * row_bytes]) or any(raster[440 * row_bytes:]):
        raise ValueError("RTL scanout has nonblack letterbox borders")
    inverse = {bytes((((i >> 5) & 7) * 255 // 7,
                      ((i >> 2) & 7) * 255 // 7, (i & 3) * 255 // 3)): i
               for i in range(256)}
    indexed = bytearray()
    for y in range(40, 440, 2):
        for x in range(0, 640, 2):
            offset = y * row_bytes + x * 3
            rgb = raster[offset:offset + 3]
            if any(raster[other:other + 3] != rgb for other in
                   (offset + 3, offset + row_bytes, offset + row_bytes + 3)):
                raise ValueError(f"inconsistent RTL 2x2 group at ({x},{y})")
            if rgb not in inverse:
                raise ValueError(f"non-RGB332 RTL palette color at ({x},{y})")
            indexed.append(inverse[rgb])
    return bytes(indexed)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--elf", type=Path, default=ROOT / "firmware/build/doom.elf")
    parser.add_argument("--assets", type=Path, default=ROOT / "firmware/build/wad.bin")
    parser.add_argument("--wad", type=Path, default=ROOT / "external/assets/freedoom1.wad")
    parser.add_argument("--output", type=Path, default=ROOT / "build/emulator")
    parser.add_argument("--frames", type=int, default=3, help="capture 1 to 8000 flips")
    parser.add_argument("--expect-timedemo-tics", type=int,
                        help="stop after the guest reports this exact timedemo completion count")
    parser.add_argument("--summary-only", action="store_true",
                        help="retain per-flip metadata without writing raw/PPM frame files")
    parser.add_argument("--profile-memory", action="store_true",
                        help="track stack pointer writes and newlib _sbrk heap high-water (slower)")
    parser.add_argument("--reference", type=Path, default=ROOT / "docs/doom-hashes.json")
    parser.add_argument("--compare-rtl", action="store_true",
                        help="require a firmware-matched reference sequence and exact hashes")
    parser.add_argument("--rtl-prefix", type=Path,
                        help="also compare decoded PREFIX_N.ppm bytes; requires --compare-rtl")
    parser.add_argument("--max-instructions", type=int, default=500_000_000,
                        help="watchdog in approximate block instructions, not retirements")
    parser.add_argument("--timeout", type=float, default=120,
                        help="host execution watchdog in seconds")
    args = parser.parse_args()
    result_path = args.output / "result.json"
    try:
        args.output.mkdir(parents=True, exist_ok=True)
        # Preserve captures, but never let an old success describe this invocation.
        result_path.unlink(missing_ok=True)
    except OSError as error:
        print(f"BLOCKER: cannot invalidate functional result {result_path}: {error}")
        return 1
    try:
        import unicorn as uc
        from unicorn import riscv_const as rv
        if uc.__version__ != "2.1.4":
            raise ValueError(f"requires unicorn==2.1.4, found {uc.__version__}")
        if uc.uc_version()[2] >> 8 != 0x020104:
            raise ValueError("native Unicorn core is not release 2.1.4")
        if args.max_instructions <= 0 or args.timeout <= 0:
            raise ValueError("watchdog limits must be positive")
        if not 1 <= args.frames <= 8000:
            raise ValueError("--frames must be between 1 and 8000")
        if args.expect_timedemo_tics is not None and args.expect_timedemo_tics <= 0:
            raise ValueError("--expect-timedemo-tics must be positive")
        if args.rtl_prefix and not args.compare_rtl:
            raise ValueError("--rtl-prefix requires --compare-rtl")
        if args.summary_only and args.rtl_prefix:
            raise ValueError("--summary-only cannot be combined with --rtl-prefix")

        # Native machine-mode smoke test. No CSR or opcode emulation fallback.
        probe = uc.Uc(uc.UC_ARCH_RISCV, uc.UC_MODE_RISCV32)
        probe.mem_map(0, 4096)
        probe.mem_write(0, struct.pack("<5I", 0x30401073, 0x30001073,
                                      0x30529073, 0x0000100F, 0x30200073))
        probe.reg_write(rv.UC_RISCV_REG_T0, 0x100)
        probe.reg_write(rv.UC_RISCV_REG_MEPC, 0x100)
        probe.emu_start(0, 16)
        if (probe.reg_read(rv.UC_RISCV_REG_MTVEC) != 0x100 or
                probe.reg_read(rv.UC_RISCV_REG_MIE) != 0 or
                probe.reg_read(rv.UC_RISCV_REG_MSTATUS) != 0):
            raise ValueError("native machine CSR/fence.i probe failed")
        probe.emu_start(16, 0x100, count=1)
        if probe.reg_read(rv.UC_RISCV_REG_PC) != 0x100:
            raise ValueError("native machine CSR/fence.i/mret probe failed")
        print("Native RV32 machine CSR/fence.i/mret probe passed (Unicorn 2.1.4)")

        elf = args.elf.read_bytes()
        image = elf_image(elf, RAM_BASE, RAM_SIZE)
        if struct.unpack_from("<I", elf, 24)[0] != RAM_BASE:
            raise ValueError("reset ROM requires ELF entry 0x80000000")
        if struct.unpack_from("<I", elf, 36)[0] & 1:
            raise ValueError("block instruction estimate requires an ELF without RVC")
        gametic_address, binary_sha256 = elf_metadata(elf, image)
        symbols = elf_symbols(elf)
        required_symbols = ("__heap_start", "__heap_end", "__stack_bottom", "__stack_top", "_sbrk")
        missing_symbols = [name for name in required_symbols if name not in symbols]
        if missing_symbols:
            raise ValueError(f"memory profiling symbols missing: {', '.join(missing_symbols)}")
        elf_sha256 = hashlib.sha256(elf).hexdigest()
        packed = args.assets.read_bytes()
        wad = args.wad.read_bytes()
        if len(packed) < 64 or len(packed) > ASSET_SIZE:
            raise ValueError("asset image must contain a header and fit in 64 MiB")
        magic, length, offset, digest = struct.unpack_from("<8sII32s", packed)
        if (magic != b"CHWAD001" or offset != 64 or length != len(wad) or
                packed[64:] != wad or hashlib.sha256(wad).digest() != digest):
            raise ValueError("wad.bin header/payload does not match the external WAD")
        expected = []
        expected_tics = []
        reference = {"path": str(args.reference), "status": "referencePending", "reason": None}
        try:
            manifest_data = args.reference.read_bytes()
            reference["sha256"] = hashlib.sha256(manifest_data).hexdigest()
            manifest = json.loads(manifest_data)
            if not isinstance(manifest, dict) or manifest.get("schema") != 1:
                raise ValueError("expected reference manifest schema 1")
            firmware = manifest["firmware"]
            if not isinstance(firmware, dict):
                raise ValueError("invalid manifest firmware metadata")
            suffix = Path(firmware["path"]).suffix
            current_digest = {".bin": binary_sha256, ".elf": elf_sha256}.get(suffix)
            if current_digest is None or firmware["sha256"] != current_digest:
                reference["reason"] = "manifest firmware digest does not match loaded ELF/image"
            elif firmware.get("elf_sha256", elf_sha256) != elf_sha256:
                reference["reason"] = "manifest ELF digest does not match loaded ELF"
            elif manifest.get("wad_bytes") != len(wad):
                reference["reason"] = "manifest WAD size does not match loaded assets"
            elif manifest.get("wad_sha256", digest.hex()) != digest.hex():
                reference["reason"] = "manifest WAD digest does not match loaded assets"
            elif not isinstance(manifest["fnv1a"], list):
                raise ValueError("manifest FNV-1a sequence must be a list")
            elif len(manifest["fnv1a"]) < args.frames:
                reference["reason"] = "manifest has no complete sequence for requested frame count"
            else:
                expected = manifest["fnv1a"][:args.frames]
                if not all(isinstance(h, str) and len(h) == 8 and
                           all(c in "0123456789abcdef" for c in h) for h in expected):
                    raise ValueError("invalid manifest FNV-1a sequence")
                if "gametics" in manifest:
                    tics = manifest["gametics"]
                    if (not isinstance(tics, list) or len(tics) < args.frames or
                            not all(type(t) is int and 0 <= t < 2**32 for t in tics[:args.frames])):
                        raise ValueError("invalid/incomplete manifest gametic sequence")
                    expected_tics = tics[:args.frames]
                reference["status"] = "ready"
        except (OSError, ValueError, KeyError, TypeError) as error:
            expected = []
            expected_tics = []
            reference["reason"] = f"reference unavailable/invalid: {error}"
        if reference["status"] == "referencePending":
            print(f"WARNING: referencePending: {reference['reason']}")
        print(f"ELF SHA-256 {elf_sha256}; binary SHA-256 {binary_sha256}")
        cpu = uc.Uc(uc.UC_ARCH_RISCV, uc.UC_MODE_RISCV32)
        cpu.mem_map(0, 4096, uc.UC_PROT_READ | uc.UC_PROT_EXEC)
        cpu.mem_write(0, struct.pack("<3I", 0x800002B7, 0x0000100F, 0x00028067))
        cpu.mem_map(RAM_BASE, RAM_SIZE)
        cpu.mem_write(RAM_BASE, bytes(image))
        cpu.mem_map(ASSET_BASE, ASSET_SIZE, uc.UC_PROT_READ)
        cpu.mem_write(ASSET_BASE, packed)
        cpu.mem_map(FB_BASE, 2 * FB_STRIDE, uc.UC_PROT_READ | uc.UC_PROT_WRITE)
        state = {"instructions": 0, "ticks": 0, "compare": 2**64 - 1,
                 "gpio": 0, "enabled": 0, "page": 0, "index": 0,
                 "failure": None, "timedemo_complete": False,
                  "minimum_sp": symbols["__stack_top"], "stack_bounds_violation": False,
                  "stack_initialized": False, "stack_write_samples": 0,
                  "stack_profile_complete": True,
                 "sbrk_calls": 0, "heap_current": symbols["__heap_start"],
                 "heap_peak": symbols["__heap_start"]}
        stack_samples = []
        palette = [0] * 256
        frames = []
        console = bytearray()
        start = time.perf_counter()

        def fail(message):
            state["failure"] = message
            cpu.emu_stop()

        def observe_stack(emu):
            if not args.profile_memory:
                return
            sp = emu.reg_read(rv.UC_RISCV_REG_SP)
            if symbols["__stack_bottom"] <= sp <= symbols["__stack_top"]:
                state["stack_initialized"] = True
                state["minimum_sp"] = min(state["minimum_sp"], sp)
            elif state["stack_initialized"]:
                state["minimum_sp"] = min(state["minimum_sp"], sp)
                state["stack_bounds_violation"] = True

        def observe_sp_value(value):
            value &= 0xFFFFFFFF
            if symbols["__stack_bottom"] <= value <= symbols["__stack_top"]:
                state["stack_initialized"] = True
                state["minimum_sp"] = min(state["minimum_sp"], value)
            elif state["stack_initialized"]:
                state["minimum_sp"] = min(state["minimum_sp"], value)
                state["stack_bounds_violation"] = True

        gpr_regs = [getattr(rv, f"UC_RISCV_REG_X{i}") for i in range(32)]

        def signed(value):
            value &= 0xFFFFFFFF
            return value - 0x100000000 if value & 0x80000000 else value

        def sign_extend(value, bits):
            sign = 1 << (bits - 1)
            return (value ^ sign) - sign

        def trunc_div(left, right):
            quotient = abs(left) // abs(right)
            return -quotient if (left < 0) != (right < 0) else quotient

        def stack_instruction(emu, address, size, user):
            state["stack_write_samples"] += 1
            observe_stack(emu)
            instruction = struct.unpack("<I", emu.mem_read(address, 4))[0]
            opcode = instruction & 0x7F
            rd, rs1 = (instruction >> 7) & 31, (instruction >> 15) & 31
            left = emu.reg_read(gpr_regs[rs1]) & 0xFFFFFFFF
            value = None
            if opcode == 0x13:
                funct3, funct7 = (instruction >> 12) & 7, instruction >> 25
                immediate = sign_extend(instruction >> 20, 12)
                shift = (instruction >> 20) & 31
                if funct3 == 0:
                    value = left + immediate
                elif funct3 == 1 and funct7 == 0:
                    value = left << shift
                elif funct3 == 2:
                    value = int(signed(left) < immediate)
                elif funct3 == 3:
                    value = int(left < (immediate & 0xFFFFFFFF))
                elif funct3 == 4:
                    value = left ^ (immediate & 0xFFFFFFFF)
                elif funct3 == 5 and funct7 == 0:
                    value = left >> shift
                elif funct3 == 5 and funct7 == 0x20:
                    value = signed(left) >> shift
                elif funct3 == 6:
                    value = left | (immediate & 0xFFFFFFFF)
                elif funct3 == 7:
                    value = left & (immediate & 0xFFFFFFFF)
            elif opcode == 0x17:
                value = (address + (instruction & 0xFFFFF000)) & 0xFFFFFFFF
            elif opcode == 0x37:
                value = instruction & 0xFFFFF000
            elif opcode in (0x67, 0x6F):
                value = (address + 4) & 0xFFFFFFFF
            elif opcode == 0x33:
                rs2 = (instruction >> 20) & 31
                left = emu.reg_read(gpr_regs[rs1]) & 0xFFFFFFFF
                right = emu.reg_read(gpr_regs[rs2]) & 0xFFFFFFFF
                funct3, funct7 = (instruction >> 12) & 7, instruction >> 25
                operations = {
                    (0, 0): lambda: left + right,
                    (0, 0x20): lambda: left - right,
                    (1, 0): lambda: left << (right & 31),
                    (2, 0): lambda: int((left ^ 0x80000000) < (right ^ 0x80000000)),
                    (3, 0): lambda: int(left < right),
                    (4, 0): lambda: left ^ right,
                    (5, 0): lambda: left >> (right & 31),
                    (5, 0x20): lambda: (left - (1 << 32) if left & 0x80000000 else left) >> (right & 31),
                    (6, 0): lambda: left | right,
                    (7, 0): lambda: left & right,
                    (0, 1): lambda: left * right,
                    (1, 1): lambda: (signed(left) * signed(right)) >> 32,
                    (2, 1): lambda: (signed(left) * right) >> 32,
                    (3, 1): lambda: (left * right) >> 32,
                    (4, 1): lambda: (-1 if right == 0 else (-0x80000000 if signed(left) == -0x80000000 and signed(right) == -1 else trunc_div(signed(left), signed(right)))),
                    (5, 1): lambda: 0xFFFFFFFF if right == 0 else left // right,
                    (6, 1): lambda: signed(left) if right == 0 else (0 if signed(left) == -0x80000000 and signed(right) == -1 else signed(left) - trunc_div(signed(left), signed(right)) * signed(right)),
                    (7, 1): lambda: left if right == 0 else left % right,
                }
                operation = operations.get((funct3, funct7))
                if operation:
                    value = operation() & 0xFFFFFFFF
            elif opcode == 0x03:
                immediate = sign_extend(instruction >> 20, 12)
                load_address = (left + immediate) & 0xFFFFFFFF
                funct3 = (instruction >> 12) & 7
                load_bytes = {0: 1, 1: 2, 2: 4, 4: 1, 5: 2}.get(funct3)
                if load_bytes:
                    loaded = int.from_bytes(emu.mem_read(load_address, load_bytes), "little")
                    if funct3 == 0:
                        value = sign_extend(loaded, 8)
                    elif funct3 == 1:
                        value = sign_extend(loaded, 16)
                    elif funct3 == 2:
                        value = loaded
                    elif funct3 == 4:
                        value = loaded
                    elif funct3 == 5:
                        value = loaded
            elif opcode == 0x73:
                csr = instruction >> 20
                csr_regs = {0x300: "MSTATUS", 0x301: "MISA", 0x304: "MIE",
                            0x305: "MTVEC", 0x340: "MSCRATCH", 0x341: "MEPC",
                            0x342: "MCAUSE", 0x343: "MTVAL", 0x344: "MIP"}
                csr_reg = csr_regs.get(csr)
                if csr_reg:
                    value = emu.reg_read(getattr(rv, f"UC_RISCV_REG_{csr_reg}"))
            if value is None:
                state["stack_profile_complete"] = False
            else:
                observe_sp_value(value)

        def sbrk_entry(emu, address, size, user):
            increment = emu.reg_read(rv.UC_RISCV_REG_A0)
            if increment & 0x80000000:
                increment -= 0x100000000
            return_pc = emu.reg_read(rv.UC_RISCV_REG_RA)
            state["sbrk_calls"] += 1
            handle = []

            def sbrk_return(returned_cpu, return_address, instruction_size, return_user):
                old_break = returned_cpu.reg_read(rv.UC_RISCV_REG_A0)
                if old_break != 0xFFFFFFFF:
                    new_break = (old_break + increment) & 0xFFFFFFFF
                    state["heap_current"] = new_break
                    state["heap_peak"] = max(state["heap_peak"], old_break, new_break)
                returned_cpu.hook_del(handle[0])

            handle.append(cpu.hook_add(uc.UC_HOOK_CODE, sbrk_return,
                                       begin=return_pc, end=return_pc))

        def block(emu, address, size, user):
            observe_stack(emu)
            # Blocks are charged on entry, including the not-yet-executed tail.
            # Firmware is RV32 without compressed instructions.
            count = size // 4
            state["instructions"] += count
            state["ticks"] = (state["ticks"] + count) & (2**64 - 1)
            if state["instructions"] > args.max_instructions:
                fail("approximate instruction watchdog exceeded")

        def read(emu, offset, size, user):
            if size != 4 or offset % 4:
                fail(f"unsupported MMIO read offset={offset:#x} size={size}")
                return 0
            values = {0: 0x10, 8: 0, 12: 0,
                      0x1000: state["ticks"] & 0xFFFFFFFF,
                      0x1004: state["ticks"] >> 32,
                      0x1008: state["compare"] & 0xFFFFFFFF,
                      0x100C: state["compare"] >> 32,
                      0x2000: 0, 0x2004: state["gpio"],
                      0x3000: state["enabled"] | (state["page"] << 2),
                      0x3004: state["page"], 0x3008: state["index"],
                      0x300C: palette[state["index"]], 0x4000: 0}
            if offset not in values:
                fail(f"unsupported MMIO read offset={offset:#x}")
            return values.get(offset, 0)

        def write(emu, offset, size, value, user):
            if size != 4 or offset % 4:
                fail(f"unsupported MMIO write offset={offset:#x} size={size}")
                return
            if offset == 4:
                console.append(value & 255)
                sys.stdout.write(chr(value & 255))
                if (value & 255) == 10:
                    sys.stdout.flush()
                if b"FATAL TRAP" in console[-32:]:
                    fail("firmware reported FATAL TRAP")
                if args.expect_timedemo_tics is not None and \
                        f"timed {args.expect_timedemo_tics} gametics".encode() in console[-96:]:
                    state["timedemo_complete"] = True
                    emu.emu_stop()
            elif offset == 12:
                pass
            elif offset in (0x1000, 0x1004, 0x1008, 0x100C):
                key = "ticks" if offset < 0x1008 else "compare"
                shift = 32 if offset & 4 else 0
                mask = 0xFFFFFFFF << shift
                state[key] = (state[key] & ~mask) | ((value & 0xFFFFFFFF) << shift)
            elif offset == 0x2004:
                state["gpio"] = value
            elif offset == 0x3000:
                state["enabled"] = value & 1
            elif offset == 0x3008:
                state["index"] = value & 255
            elif offset == 0x300C:
                palette[state["index"]] = value & 0xFFFFFF
            elif offset == 0x3004:
                if value not in (0, 1) or not state["enabled"]:
                    fail("invalid or disabled video flip")
                    return
                state["page"] = value
                pixels = bytes(emu.mem_read(FB_BASE + value * FB_STRIDE, PIXELS))
                fnv = 2166136261
                for pixel in pixels:
                    fnv = ((fnv ^ pixel) * 16777619) & 0xFFFFFFFF
                number = len(frames) + 1
                observe_stack(emu)
                stack_samples.append(emu.reg_read(rv.UC_RISCV_REG_SP))
                name = f"frame_{number}.raw"
                if not args.summary_only:
                    args.output.joinpath(name).write_bytes(pixels)
                    rgb = b"".join(palette[p].to_bytes(3, "big") for p in pixels)
                    args.output.joinpath(f"frame_{number}.ppm").write_bytes(
                        b"P6\n320 200\n255\n" + rgb)
                frames.append({"frame": number, "page": value,
                                "raw": None if args.summary_only else name,
                               "fnv1a": f"{fnv:08x}",
                               "expected": expected[number - 1] if expected else None,
                                "gametic": struct.unpack("<I", emu.mem_read(gametic_address, 4))[0],
                                "expected_gametic": expected_tics[number - 1] if expected_tics else None,
                               "unique_pixel_values": len(set(pixels)),
                               "approx_instructions": state["instructions"],
                               "timer_ticks": state["ticks"]})
                print(f"\nFUNCTIONAL_FLIP frame={number} fnv1a={fnv:08x} "
                      f"tic={frames[-1]['gametic']}", flush=True)
                if number == args.frames:
                    emu.emu_stop()
            else:
                fail(f"unsupported MMIO write offset={offset:#x}")

        cpu.mmio_map(0x10000000, 0x5000, read, None, write, None)
        cpu.hook_add(uc.UC_HOOK_BLOCK, block)
        if args.profile_memory:
            cpu.hook_add(uc.UC_HOOK_CODE, sbrk_entry,
                         begin=symbols["_sbrk"], end=symbols["_sbrk"])
            # Hook only instructions that write x2. Decode their architectural
            # result before execution so a short-lived frame is not missed.
            for site in stack_pointer_write_sites(elf):
                cpu.hook_add(uc.UC_HOOK_CODE, stack_instruction, begin=site, end=site)
        print("WARNING: functional only; timer = block instruction estimate at 50 MHz; "
              "no cycle accuracy, interrupts, UART serialization, or physical scanout.")
        try:
            cpu.emu_start(0, 0xFFFFFFFF, timeout=int(args.timeout * 1_000_000))
        except uc.UcError as error:
            state["failure"] = f"Unicorn execution blocker: {error}"
        elapsed = time.perf_counter() - start
        progressing = len(frames) > 1 and all(b["gametic"] > a["gametic"]
                                              for a, b in zip(frames, frames[1:]))
        nonuniform = bool(frames) and all(f["unique_pixel_values"] > 1 for f in frames)
        if state["failure"] is None:
            if args.expect_timedemo_tics is not None and not state["timedemo_complete"]:
                state["failure"] = "guest did not report the exact requested timedemo completion"
            elif args.expect_timedemo_tics is None and len(frames) != args.frames:
                state["failure"] = "execution stopped before requested flips (host timeout or end)"
            elif not nonuniform:
                state["failure"] = "captured a uniform/blank image"
            elif args.frames > 1 and not progressing:
                state["failure"] = "guest gametic did not advance between every captured flip"
            elif args.profile_memory and not state["stack_profile_complete"]:
                state["failure"] = "stack profiler encountered an unsupported x2 write"
            elif args.profile_memory and state["stack_bounds_violation"]:
                state["failure"] = "observed stack pointer outside the linker stack bounds"
        functional_success = state["failure"] is None
        if expected:
            reference["status"] = ("matched" if len(frames) == args.frames and
                                   [f["fnv1a"] for f in frames] == expected and
                                   (not expected_tics or [f["gametic"] for f in frames] == expected_tics)
                                   else "mismatch")
            if reference["status"] == "mismatch":
                reference["reason"] = "captured hashes/tics do not match the complete reference sequence"
        pixel_comparison = {"status": "notRequested", "failure": None}
        if args.rtl_prefix:
            pixel_comparison["status"] = "matched"
            try:
                if not expected or len(frames) != args.frames:
                    raise ValueError("decoded byte comparison requires an applicable complete reference/run")
                for frame in frames:
                    path = Path(f"{args.rtl_prefix}_{frame['frame']}.ppm")
                    ppm = path.read_bytes()
                    ppm_digest = hashlib.sha256(ppm).hexdigest()
                    if manifest.get("hashes", {}).get(path.name) != ppm_digest:
                        raise ValueError(f"{path}: PPM SHA-256 missing from or different to manifest")
                    decoded = rtl_indexed_pixels(ppm)
                    raw = args.output.joinpath(frame["raw"]).read_bytes()
                    if len(raw) != PIXELS:
                        raise ValueError("native raw capture must contain exactly 64,000 bytes")
                    frame["rtl_pixels"] = {"path": str(path), "ppm_sha256": ppm_digest,
                                           "indexed_sha256": hashlib.sha256(decoded).hexdigest(),
                                           "raw_sha256": hashlib.sha256(raw).hexdigest(),
                                           "bytes": len(decoded), "matched": decoded == raw}
                    if decoded != raw:
                        first = next(i for i, (a, b) in enumerate(zip(decoded, raw)) if a != b)
                        raise ValueError(f"{path}: decoded indexed bytes differ at pixel {first}")
                    print(f"PASS RTL_BYTES frame={frame['frame']} bytes={len(decoded)}", flush=True)
            except (OSError, ValueError, AttributeError) as error:
                pixel_comparison["status"] = "mismatch"
                pixel_comparison["failure"] = str(error)
        success = (functional_success and (not args.compare_rtl or reference["status"] == "matched")
                   and pixel_comparison["status"] != "mismatch")
        failure = state["failure"]
        if not success and failure is None:
            failure = (pixel_comparison["failure"] or
                       f"required RTL comparison: {reference['status']}: {reference['reason']}")
        result = {"success": success, "functional_success": functional_success,
                  "failure": failure, "unicorn": uc.__version__, "reference": reference,
                  "rtl_pixel_comparison": pixel_comparison,
                  "requested_frames": args.frames, "gametic_address": f"{gametic_address:08x}",
                  "timedemo_expected_tics": args.expect_timedemo_tics,
                  "timedemo_completion_observed": state["timedemo_complete"],
                  "gametic_progressing": progressing, "images_nonuniform": nonuniform,
                  "elf_sha256": elf_sha256, "binary_sha256": binary_sha256,
                  "wad_sha256": digest.hex(),
                  "asset_sha256": hashlib.sha256(packed).hexdigest(), "frames": frames,
                   "approx_instructions": state["instructions"], "elapsed_seconds": elapsed,
                    "stack_pointer_at_flips": stack_samples,
                    "minimum_sampled_stack_pointer": min(stack_samples) if stack_samples else None,
                   "memory_profile": ({
                       "stack_bottom": f"{symbols['__stack_bottom']:08x}",
                       "stack_top": f"{symbols['__stack_top']:08x}",
                        "minimum_observed_sp": f"{state['minimum_sp']:08x}",
                        "stack_bytes_used_estimate": symbols["__stack_top"] - state["minimum_sp"],
                        "stack_write_samples": state["stack_write_samples"],
                        "stack_profile_complete": state["stack_profile_complete"],
                        "stack_bounds_violation": state["stack_bounds_violation"],
                       "heap_start": f"{symbols['__heap_start']:08x}",
                       "heap_end": f"{symbols['__heap_end']:08x}",
                       "heap_current_break": f"{state['heap_current']:08x}",
                        "heap_peak_break": f"{state['heap_peak']:08x}",
                        "heap_peak_bytes": state["heap_peak"] - symbols["__heap_start"],
                        "sbrk_calls": state["sbrk_calls"],
                        "stack_measurement": "minimum architectural SP sampled at each executed x2-destination instruction, including decoded post-state; block-entry sampling provides an additional check",
                        "heap_measurement": "maximum successful newlib _sbrk break observed on every return; includes allocator metadata and retained arena"
                    } if args.profile_memory else None),
                   "pc": f"{cpu.reg_read(rv.UC_RISCV_REG_PC):08x}"}
        args.output.joinpath("console.txt").write_bytes(console)
        result_path.write_text(json.dumps(result, indent=2) + "\n", encoding="ascii")
        print(f"\n{'PASS' if functional_success else 'FAIL'} functional Doom: {len(frames)} flips, "
              f"{state['instructions']} approximate instructions, {elapsed:.3f}s")
        print(f"RTL reference: {reference['status']}")
        if args.rtl_prefix:
            print(f"RTL indexed bytes: {pixel_comparison['status']}")
        if not success:
            label = "RTL COMPARISON FAILED" if functional_success else "BLOCKER"
            print(f"{label}: {failure}; PC={result['pc']}")
        return 0 if success else 1
    except (ImportError, OSError, ValueError, struct.error) as error:
        failure = f"functional_soc: {error}"
    except uc.UcError as error:
        failure = f"native Unicorn setup/privileged execution: {error}"
    print(f"BLOCKER: {failure}")
    result = {"success": False, "functional_success": False, "failure": failure,
              "unicorn": None, "reference": {"path": str(args.reference), "status": "notStarted", "reason": failure},
              "rtl_pixel_comparison": {"status": "notRequested", "failure": None},
              "requested_frames": args.frames, "gametic_address": None,
              "gametic_progressing": False, "images_nonuniform": False,
              "elf_sha256": None, "binary_sha256": None, "wad_sha256": None,
              "asset_sha256": None, "frames": [], "approx_instructions": 0,
              "elapsed_seconds": None, "pc": None}
    try:
        result_path.write_text(json.dumps(result, indent=2) + "\n", encoding="ascii")
    except OSError as error:
        print(f"BLOCKER: cannot write failed functional result {result_path}: {error}")
    return 1


if __name__ == "__main__":
    sys.exit(main())
