# Project Status

## Cache UVM Follow-up: 2026-12-12

- Fixed CPU driver launch synchronization after sequence idle time; added five
  coherent mid-traffic reset/recovery scenarios. Backing truth now updates on
  observed write acceptance, so cancelled acknowledgments preserve memory state.
- Five UVM tests × seeds 1/101: **10/10 PASS**. Ten bit-exact cycle replays of the
  unchanged RTL also passed. Full regression retained 100% of defined functional
  covergroup bins. Eight portable parser/report-validation self-tests passed.
- Functional text/HTML reporting works after setting `XILINX_VIVADO`. Native
  code source-detail rendering still crashes; complete vendor file-summary data
  is validated and rendered into self-contained per-seed HTML/JSON reports.
  The native failure is recorded, not represented as a successful detailed report.
  Full-regression RTL metrics: statement 98.8889%, branch 93.4783%, condition
  84.2105%, both seeds; checked replay scope, no merged code-coverage claim.
- Positive/coverage evidence: `build/uvm_cache/20261212_130113_847ba522/`.
  Fresh negative checker test passed:
  `build/uvm_cache/20261212_130530_64bd30a5/`.
- Fresh `python scripts/verify_all.py lint unit cpu monitors soc` passed with
  the documented local tool environment, including exact diagnostic-frame check.
  RTL, portable tests/runners and GitHub workflows remain unchanged.

## Standalone Cache UVM: 2026-12-11 (historical initial implementation)

- Added `sim/uvm_cache/` and `scripts/run_uvm.py`, separate from portable CI.
  Actual cache RTL, existing unit tests, portable runners and workflows are unchanged.
- Vivado Simulator 2021.1 / build 3247384, installed UVM 1.2: all four tests passed
  at seeds 1 and 101 (eight runs); zero scoreboard mismatches. Both full-regression
  seeds reached 100% of the three defined functional covergroups; merged `xcrg`
  text report agrees. No exhaustive verification or code-coverage closure claim.
- `-cc_type sbct` elaboration passed after Windows path normalization. Code
  databases are retained; Vivado 2021.1 HTML reporting crashes locally, so the
  runner produces functional text reports and claims no code percentage.
- Negative scoreboard self-check passed: exactly one deliberately corrupted
  expected read triggered `SB_DATA_MISMATCH` and failed test completion.
- Five portable runner-log self-tests passed. Fresh
  `python scripts/verify_all.py lint unit cpu monitors soc` passed with the
  documented OSS CAD Suite/WinLibs environment after an initial missing-compiler
  failure; exact diagnostic frame comparison passed. No remote CI run is claimed.
- Positive evidence: `build/uvm_cache/20261211_215617_df0021f8/`;
  negative evidence: `build/uvm_cache/20261211_215841_0ffcc1df/`.
  These ignored local directories contain source hashes and logs.

See [verification](docs/verification.md#standalone-cache-uvm-local-vivado-flow)
for architecture, commands, coverage definitions and limitations, including no
UVM mid-traffic reset or IEEE 1800.2 library-conformance certification.

## Local Revalidation: 2026-12-07 to 2026-12-08

Starting revision: `657c71f4344846fa6cc35fb2793b2e222f7d2dbc`, clean before the
audit. Audit commands ran at several points as local changes accumulated; each
manifest records the source hashes, tool environment, command, duration, exit
code and log digest for that run. The table summarizes the latest recorded
evidence by area, not one simultaneous checkout identity. The completion checks
below identify the final local-worktree regression run. See
[the audit report](docs/audit-2026-12.md) for individual manifests and prior attempts.

| Check | Result |
| --- | --- |
| RTL lint | PASS: 10 files, zero errors, one empty-output warning |
| Host tools / frame checker / Doom log checker | PASS: 25 / 7 / 4 tests |
| Runner regressions / native storage parser | PASS: 5 regressions; C parser with WinLibs GCC 15.2, `-Werror`, and actual WAD |
| RTL units, seeded CPU, protocol monitors | PASS using OSS CAD Suite Icarus 14.0; CPU traces include directed trap/CSR cases; divider, cache, cache-port wrapper, bus, peripherals, video and all 8 monitor rejection cases |
| Local Icarus runtime recovery | PASS: suite DLL path precedence fixed `vvp` access violations; fresh `python scripts/run.py unit` passed |
| Alternate verification matrix | PASS: video 10/17 ns half-clocks, 7 ns phase; UART 50 MHz / 115200 baud (`BIT_CLKS=434`) |
| Official ISA tests | PASS: 95 binaries; 1 inapplicable, none build-blocked (legacy JALR uses generated two-NOP x0 compatibility input; all signature words match) |
| Stack/heap profiling | PASS: six-frame Unicorn run; SP sampled at each executed x2 write and `_sbrk` break tracked. Estimated stack depth 2,208 bytes; heap peak 4,549,072 bytes. Evidence: `build/emulator/audit-memory-profile-final/result.json`; functional-emulator scope. |
| Diagnostic RTL simulation | PASS: exact 640x480 pixel comparison |
| Clean and incremental firmware | PASS with xPack GCC 15.2.0-1; artifact and saved baseline consistency checks pass |
| Formal | PASS: divider, arbiter and UART FIFO prove/cover tasks, six jobs total |
| Yosys XC7 synthesis | PASS: `xc7s50csga324-1` capacity mapping; resource assessment only |
| Vivado synthesis and OOC place/route | PASS on Vivado 2021.1; clocks meet stated constraints after five first-stage CDC exceptions; WNS +0.531 ns |
| RTL Doom | PASS: two fresh six-frame runs; checker confirms baseline hashes and metrics |
| Unicorn vs fresh RTL captures | PASS: all 64,000 indexed bytes match for each of 6 frames |
| Extended workload | PASS: Unicorn 100 flips, advancing tics 2–101; functional only, no 100-frame golden sequence or RTL timing claim |
| Hardware / board timing / bitstream | NOT RUN: no selected memory, board wrapper, pins or I/O timing constraints |
| Scheduled/manual GitHub jobs | Configured but NOT RUN remotely |

## Final Completion Checks: 2026-12-08

These commands ran against the final tool and test source state. Their manifests
record the exact source hashes and logs. Status and audit prose records those
results; no executable source changed afterward. The evidence directory is
ignored local output, not a checked-in artifact bundle.

| Command | Observed result |
| --- | --- |
| `python scripts/doctor.py` with the documented OSS CAD Suite / WinLibs path order and `XILINX_VIVADO` set | PASS: Icarus/VVP, Verilator, Yosys/Slang, host GCC, Make, and RV32 cross-GCC capability probes; Vivado 2021.1, SBY and Z3 version probes only. `build/evidence/completion-final-tool-preflight.json` |
| `python scripts/verify_all.py lint unit cpu monitors firmware` | PASS: lint, 25 host tests, 5 runner regressions, native storage test, RTL units including cache-port, 9 seeded CPU cases, all 8 monitor rejection cases, and firmware build. `build/evidence/completion-final-verify-all.json` |
| CI workflow parse and trigger/job assertions | PASS: YAML parsed; push/PR job is unconditional; formal/synthesis and Doom jobs are schedule/manual-only with the documented timeout. `build/evidence/completion-final-workflow-parse.json` |
| GitHub push workflow on `d98d099` | PASS: [run 48130751435](https://github.com/s3l1a/chip-soc/actions/runs/48130751435); bounded push checks passed. Scheduled/manual jobs were skipped. |
| One-frame Verilator diagnostic followed by `tools/verify_frame.py --diagnostic` | PASS: fresh capture and exact pixel check. `completion-final-diagnostic*.json` |
| `python scripts/check_doom.py` | PASS: validates the saved two-run six-frame acceptance artifacts; does not execute Doom. `completion-final-doom-baseline.json` |
| Frame/Doom-log checker self-tests and actual packed-WAD C parser | PASS. `completion-final-frame-selftest.json`, `completion-final-doom-parser-selftest.json`, `completion-final-wad-parser.json` |

The preflight's `VERSION ONLY` results are not functional test passes. The
Vivado result remains the separately recorded generic OOC run below, not a board
implementation or board-timing result. The GitHub push job passed for `d98d099`;
the scheduled/manual ISA, formal/synthesis and Doom-acceptance jobs remain unrun.

Vivado still reports 71 unconstrained inputs, 379 unconstrained outputs, 40
BRAM async-control warnings, missing configuration-voltage properties and OOC
unused-port routing warnings. The result is not board timing closure. Raw logs and
manifests are in `build/evidence/`; reports/checkpoints are in `build/vivado/`.
The cache warning source-level reset/write-enable trace is documented in the audit
report; it does not establish mapped-RAM reset safety. No DRC waiver or cache RTL
reset change was made. The audit archive is `build/audit-evidence.zip`.

Fresh cache-port wrapper checks now cover cached hits and write-through update,
cache/bypass regions and address boundaries, refill error/retry, FENCE.I
invalidation, and reset cancelling an accepted refill. Simulation coverage is not
formal proof. The 100-flip Unicorn run is not an RTL timedemo completion.

## Historical baseline

The remaining sections preserve the results recorded on 2026-10-13 and shipped
in `657c71f`. They are not new executions from this audit. Where the original
record does not identify a measurement commit, its inclusion in that baseline
is the available source identity, not proof of the exact measured checkout.

### Recorded RTL Result

The original SystemVerilog CPU and complete SoC execute DoomGeneric with legal
Freedoom data in Verilator. Two fresh six-frame runs advanced game tics 2-7,
matched all captures, and passed CPU, bus, cache-protocol and framebuffer-bound
assertions. Independent Unicorn execution matched all 64,000 indexed bytes of
every frame. This checks a short deterministic segment, not full demo completion.

Original code is MIT. No commercial WAD or generated build artifact is
committed.

## Evidence Matrix

| Area | Implemented | Tested | Formally Verified | Synthesized | Vivado Implemented | Hardware Tested |
| --- | --- | --- | --- | --- | --- | --- |
| Custom RV32IM/Zicsr/Zifencei CPU | Yes | Directed, official I/M, arithmetic reference | No full CPU proof | XC7/Yosys | No | No |
| Iterative divider | Yes | 264,632 cases | Completion/control; not all arithmetic | XC7/Yosys | No | No |
| Valid/ready protocol monitors | Yes | Legal and 8 negative tests | Included in scoped arbiter harness | Checkers excluded | No | No |
| Locked round-robin arbitration | Yes | Randomized and directed | Safety induction and covers | XC7/Yosys | No | No |
| 16 KiB I/D caches and bypass | Yes | Reset, refill, hit, conflict, faults, strobes | No full cache proof | BRAM inference checked | No | No |
| Behavioral RAM/assets | Yes | Random latency, writes, bounds and Doom | No | Not physical RTL | No | No |
| UART / timer / GPIO | Yes | Serial/FIFO/timer/inputs and firmware | FIFO bounds/control at BIT_CLKS=16 | XC7/Yosys | No | No |
| Indexed framebuffer / video | Yes | Full timing/pixel/flip tests, two clock ratios | No CDC proof | BRAM inference checked | No | No |
| Bare-metal boot/runtime | Yes | Build, host tests and RTL diagnostic | Not applicable | Boot ROM mapped | No | No |
| Doom/newlib platform | Yes | Functional and complete RTL six-frame segment | Not applicable | Generic SoC mapped; software not synthesized | No | No |
| CI configuration | Yes | GitHub lint, units, firmware, Doom build and graphical diagnostic PASS | Not applicable | Not applicable | No | No |

## Completed Gates

1. Repository, protocol, memory/register specifications, licenses and tooling.
2. Bus monitors and scoped formal arbitration checks.
3. Custom CPU with behavioral memory.
4. Directed RV32I/M and divide corner tests.
5. CSR, precise traps, timer interrupt, FENCE and FENCE.I tests.
6. Official applicable ISA subsets and independent arithmetic differential checks.
7. Locked interconnect and external-memory simulation models.
8. Two 16 KiB caches, burst refills, reset and fence invalidation.
9. UART, timer, GPIO/input tests.
10. Dual-clock BRAM video, palette, timing and page-flip tests.
11. Reset-vector boot through ROM into preloaded application RAM.
12. C runtime and exact graphical diagnostic.
13. Doom in a functional emulator with image/tic comparison.
14. Six-frame deterministic Doom segment on the complete RTL SoC in Verilator.
15. Measured performance and packed framebuffer-store optimization.

Completion here means the specific evidence described in the linked documents,
not every conceivable ISA encoding, game level, formal property or board behavior.

## Measurements

Both final RTL Doom runs: 626,567,682 cycles, 87,905,457 retired instructions,
83,780,800 external bytes and 128,000 framebuffer write transactions. The final
four frame intervals were 39,480,000 cycles each. Startup is included in the
12.531354 simulated seconds and 6.685694 MB/s average external traffic.

`docs/doom-hashes.json` records the firmware, assets, captures and exact metrics.
`scripts/check_doom.py` validates both logs and captures and rejects stale binaries.
The initial four game images repeat because the demo starts stationary; guest
tics advance, and frames five and six change and match the independent emulator.

Yosys XC7 mapping passed with the dense 16 KiB ROM budget: 11,549 logic LUTs plus
80 nominal LUTRAM LUTs, 2,673 FF, 46 BRAM36 equivalents, 5 DSP and 2 BUFG.
This fits XC7S50 resource counts but does not establish routed timing or pin fit.

GitHub [Verification run 38425351836](https://github.com/s3l1a/chip-soc/actions/runs/38425351836)
passed on 2026-10-13 for the initial commit `657c71f` on Ubuntu 24.04. Its
successful job ran the then-configured lint, unit/CPU/monitor checks, diagnostic
and boot builds, Doom build-only, and graphical diagnostic comparison. It did
not run ISA, formal, synthesis or Doom acceptance jobs. This is historical CI
evidence for the initial commit, not the later local audit changes.

## Blocked at the 2026-10 baseline

- Vivado was unavailable at that baseline, so vendor synthesis, placement/routing,
  WNS, unconstrained-path signoff, DRC, methodology, clock-interaction and CDC
  reports had not run then.
  Reproduce locally with `scripts/vivado.tcl`; no bitstream is generated.
- No external RAM module or pinout is selected. The Boolean Board's BRAM is not
  sufficient for Doom runtime memory; QSPI is not writable working RAM.
- The tested Freedoom WAD exceeds both 16 MiB QSPI and the 8 MiB RAM asset
  reservation. Simulation expands read-only assets to 64 MiB. Physical operation
  needs a suitable storage expansion or smaller legally supplied asset.
- Hardware RAM initialization, QSPI/UART loading, HDMI/TMDS serialization and
  complete board electrical constraints are not implemented or tested.
- No physical board has been supplied or programmed.

## Planned

- Complete 7,117-tic timedemo and prolonged RTL gameplay; the measured RTL rate
  still implies roughly 90 hours for a full run. Functional Unicorn stack/heap
  profiling is recorded, but does not measure RTL runtime memory use.
- Broader trusted-model differential checking beyond arithmetic and the official
  I/M reference signatures; current ACT4 and full privileged conformance.
- Formal cache/refill and video CDC properties, plus FIFO payload ordering and
  broader parameters beyond the existing count/pointer proof. Metastability and
  implementation CDC signoff remain separate work.
- Pipeline/performance improvements after preserving all verification results.
- Hardware loader, selected RAM controller, real storage, Boolean wrapper and
  display output, followed by board bring-up. Audio remains optional.

See `docs/verification.md`, `docs/isa-tests.md`, `formal/README.md`, and
`docs/synthesis.md` for exact commands, assumptions and exclusions.
