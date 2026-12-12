# Chip: Simulation-First RISC-V SoC

An original SystemVerilog RV32IM machine-mode SoC with caches, peripherals,
dual-clock indexed video, bare-metal firmware, and a DoomGeneric port. The custom
CPU executes the firmware in RTL simulation; no host-side rendering shortcut is
used.

## Current state

- The December 2026 local audit passed RTL lint and units, seeded CPU and monitor
  checks, 95 applicable official ISA executions, scoped formal jobs, firmware and
  artifact checks, Yosys resource assessment, and generic Vivado OOC synthesis and
  place/route. The bounded GitHub push workflow passed for commit `d98d099`;
  scheduled/manual jobs remain unrun. [STATUS.md](STATUS.md) separates local,
  remote and historical evidence.
- Two recorded Verilator runs executed a deterministic six-frame Freedoom segment
  through the RTL CPU (game tics 2–7). All frames match the fixed capture baseline;
  an independent Unicorn run matches all 64,000 indexed pixels per frame. This is
  a short acceptance segment, not the complete 7,117-tic timedemo.
- Hardware implementation is outside the completed scope. There is no board
  wrapper, writable external RAM controller, loader, display circuitry, bitstream,
  or physical-board result. See [the board boundary](docs/boolean-board.md).

## Set up and verify

Use Python 3.12 or newer. Install the pinned Python dependencies, native build
tools, Icarus, Verilator, and an RV32IM/ILP32 newlib cross-toolchain. Windows
portable tool installation and process-local environment setup are in
[docs/tooling.md](docs/tooling.md); firmware and optional asset setup are in
[docs/software.md](docs/software.md). From the repository root:

```sh
python -m pip install -r tools/requirements.txt
python scripts/doctor.py
python scripts/build_firmware.py all
python scripts/verify_all.py lint unit cpu monitors soc
```

The diagnostic simulation task expects the firmware produced by `build_firmware.py`.
It generates ignored outputs under `build/` and `firmware/build/`. `doctor.py`
runs short tool capability probes; it does not run the project verification suites.
For fresh, attributable logs and manifests, use
`python scripts/record_check.py --name lint -- python scripts/run.py lint`.

## Principal checks

Run from the repository root. Checks needing extra inputs list their setup in the
linked guide.

| Check | Command |
| --- | --- |
| RTL lint and elaboration | `python scripts/run.py lint` |
| RTL, host software, and native storage units | `python scripts/run.py unit` |
| Seeded CPU, monitor, diagnostic build/run | `python scripts/verify_all.py cpu monitors soc` |
| Official pinned ISA subsets (network fetch on first use) | `python tools/isa_tests.py all` |
| Functional Doom (built firmware and verified WAD required) | `python tools/functional_soc.py --frames 6` |
| Validate saved six-frame Doom results (build outputs required) | `python scripts/check_doom.py` |
| Yosys XC7 resource assessment | `python scripts/synth_yosys.py --rom-budget` |
| Scoped formal prove/cover jobs | See [formal instructions](formal/README.md) |
| Vivado generic OOC assessment | See [synthesis instructions](docs/synthesis.md) |
| Standalone cache UVM, local Vivado Simulator | `python scripts/run_uvm.py --cov` |

The standalone cache UVM flow passed five tests at two seeds locally on Vivado
2021.1, including mid-traffic reset, plus its intentional scoreboard-mismatch
self-check. Functional HTML and per-seed RTL code-summary reports are generated;
the latter use cycle-checked replay and validated recovery from a vendor
source-detail rendering failure. Defined functional covergroups reached 100%;
this is not exhaustive RTL coverage. Architecture,
vendor reporting limitations, and evidence are in
[verification](docs/verification.md#standalone-cache-uvm-local-vivado-flow).

Simulation, directed ISA subsets, scoped formal proofs, emulator measurements,
and OOC synthesis each support different claims; none implies full ISA
certification, whole-design formal proof, board timing closure, or hardware
operation. The exact limitations and evidence are summarized in
[STATUS.md](STATUS.md) and retained in [the dated audit](docs/audit-2026-12.md).

## Documentation and licenses

- [Architecture](docs/architecture.md), [memory/register map](docs/memory-map.md),
  [CPU](docs/cpu.md), [bus/cache](docs/bus.md), and [video](docs/video.md)
- [Bare-metal software and legal assets](docs/software.md),
  [RTL simulation](docs/simulation.md), [functional emulator](docs/emulator.md)
- [Verification details](docs/verification.md), [ISA results](docs/isa-tests.md),
  [synthesis assessment](docs/synthesis.md), and [prototype audit](docs/prototype-audit.md)
- Original project contributions are MIT-licensed (`LICENSE`). DoomGeneric is
  GPL-2.0-or-later; toolchain libraries and Freedoom data retain separate terms.
  See [THIRD_PARTY.md](THIRD_PARTY.md) before distributing a linked binary or data.
