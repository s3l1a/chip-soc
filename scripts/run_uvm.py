"""Standalone UVM 1.2 cache verification using the installed Vivado Simulator library."""
import argparse
import glob
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time
import hashlib
import datetime
import uuid
from cache_coverage_report import render_summary

ROOT = Path(__file__).resolve().parents[1]
BUILD_DIR = ROOT / "build" / "uvm_cache"
COMMANDS = []
CODE_COVERAGE = False
VIVADO_VERSION = ''
SNAPSHOT = "tb_cache_uvm_snap"

ALL_TESTS = (
    "cache_smoke_test",
    "cache_thrash_backpressure_test",
    "cache_error_fence_test",
    "cache_full_regression_test",
    "cache_reset_test",
)

DEFAULT_SEEDS = (1, 101, 20261211, 77777, 424242)


def discover_vivado_bin():
    """Auto-discover Vivado bin directory containing xvlog, xelab, xsim, and xcrg."""
    suffix = ".bat" if os.name == "nt" else ""
    on_path = shutil.which("xvlog" + suffix) or shutil.which("xvlog")
    if on_path:
        return Path(on_path).resolve().parent

    candidates = []
    for env_var in ("XILINX_VIVADO", "VIVADO"):
        val = os.environ.get(env_var)
        if val:
            p = Path(val)
            if p.is_file():
                candidates.append(p.parent)
            else:
                candidates.extend([p / "bin", p])

    if os.name == "nt":
        for drive in ("C:", "D:", "E:", "F:"):
            for pattern in (
                f"{drive}/Xilinx/Vivado/*/bin",
                f"{drive}/vivado/Vivado/*/bin",
                f"{drive}/Xilinx/*/Vivado/*/bin",
            ):
                for match in sorted(glob.glob(pattern), reverse=True):
                    candidates.append(Path(match))
    else:
        for pattern in (
            "/tools/Xilinx/Vivado/*/bin",
            "/opt/Xilinx/Vivado/*/bin",
            "/usr/local/Xilinx/Vivado/*/bin",
        ):
            for match in sorted(glob.glob(pattern), reverse=True):
                candidates.append(Path(match))

    for bindir in candidates:
        xvlog = bindir / ("xvlog.bat" if os.name == "nt" else "xvlog")
        xelab = bindir / ("xelab.bat" if os.name == "nt" else "xelab")
        xsim = bindir / ("xsim.bat" if os.name == "nt" else "xsim")
        if xvlog.is_file() and xelab.is_file() and xsim.is_file():
            return bindir.resolve()

    raise SystemExit(
        "MISSING TOOL: Xilinx Vivado Simulator (xvlog/xelab/xsim) not found on PATH, "
        "XILINX_VIVADO, or standard Xilinx install locations. UVM tests NOT EXECUTED."
    )


def tool_path(bindir: Path, name: str) -> str:
    exe = bindir / (f"{name}.bat" if os.name == "nt" else name)
    if not exe.is_file():
        raise SystemExit(f"MISSING TOOL: {exe} not found.")
    return str(exe)


def run_cmd(args, cwd: Path, log_path: Path = None, check: bool = True, env=None):
    print("+", " ".join(map(str, args)), flush=True)
    command = [str(arg).replace('\\', '/') for arg in args]
    COMMANDS.append(command)
    (cwd / 'commands.json').write_text(json.dumps(COMMANDS, indent=2), encoding='utf-8')
    if os.name == 'nt' and command[0].lower().endswith(('.bat', '.cmd')):
        command = ' '.join('"' + arg + '"' for arg in command)
    if log_path is not None:
        log_path.parent.mkdir(parents=True, exist_ok=True)
        with log_path.open("w", encoding="utf-8") as f:
            res = subprocess.run(
                command,
                cwd=cwd,
                stdout=f,
                stderr=subprocess.STDOUT,
                text=True,
                env=env,
                timeout=600,
            )
    else:
        res = subprocess.run(
            command,
            cwd=cwd,
            capture_output=True,
            text=True,
            env=env,
            timeout=600,
        )
        (cwd / f'command_{len(COMMANDS):03d}.log').write_text(
            res.stdout + res.stderr, encoding='utf-8')
    if check and res.returncode != 0:
        if log_path is not None and log_path.is_file():
            tail = "\n".join(log_path.read_text(encoding="utf-8", errors="replace").splitlines()[-60:])
            print(f"Command failed (exit {res.returncode}). Log tail ({log_path}):\n{tail}", flush=True)
        else:
            print(res.stdout + res.stderr, flush=True)
        raise RuntimeError(f"Command failed with exit code {res.returncode}: {' '.join(map(str, args))}")
    return res


def compile_and_elaborate(bindir: Path, enable_cov: bool, env: dict):
    global CODE_COVERAGE
    BUILD_DIR.mkdir(parents=True, exist_ok=True)
    xvlog = tool_path(bindir, "xvlog")
    xelab = tool_path(bindir, "xelab")

    sources = [
        ROOT / "formal" / "protocol_monitor.sv",
        ROOT / "rtl" / "cache" / "direct_mapped_cache.sv",
        ROOT / "sim" / "uvm_cache" / "cache_cpu_if.sv",
        ROOT / "sim" / "uvm_cache" / "cache_mem_if.sv",
        ROOT / "sim" / "uvm_cache" / "cache_uvm_pkg.sv",
        ROOT / "sim" / "uvm_cache" / "tb_cache_uvm_top.sv",
    ]
    include_dir = ROOT / "sim" / "uvm_cache"

    xvlog_log = BUILD_DIR / "xvlog.log"
    xvlog_log.unlink(missing_ok=True)
    xvlog_cmd = [
        xvlog,
        "--sv",
        "-L",
        "uvm",
        "-i",
        str(include_dir),
        "--log",
        str(xvlog_log),
        '--work', 'cache_tb',
        *[str(s) for s in sources if s.name not in ('direct_mapped_cache.sv', 'tb_cache_uvm_top.sv')],
    ]
    run_cmd(xvlog_cmd, cwd=BUILD_DIR, env=env)
    run_cmd([xvlog, '--sv', '-L', 'uvm', '-L', 'cache_tb',
             str(ROOT / 'rtl/cache/direct_mapped_cache.sv'),
             str(ROOT / 'sim/uvm_cache/tb_cache_uvm_top.sv')], cwd=BUILD_DIR, env=env)

    xelab_log = BUILD_DIR / "xelab.log"
    xelab_log.unlink(missing_ok=True)

    base_xelab_cmd = [
        xelab,
        "tb_cache_uvm_top",
        "-L",
        "uvm",
        '-L', 'cache_tb',
        "-s",
        SNAPSHOT,
        "--timescale",
        "1ns/1ps",
        "--log",
        str(xelab_log),
    ]

    run_cmd(base_xelab_cmd, cwd=BUILD_DIR, env=env)
    if enable_cov:
        run_cmd([xvlog, '--sv', str(ROOT / 'sim/uvm_cache/tb_cache_replay.sv')],
                cwd=BUILD_DIR, env=env)
        # Keep RTL metrics separate from class/clocking-block infrastructure.
        # Instrument the checked, module-only replay snapshot.
        base_xelab_cmd = [xelab, 'tb_cache_replay', '-s', 'cache_replay',
                          '--timescale', '1ns/1ps', '--log', 'xelab_replay.log']
        # Try -cc_type sbct first; if Vivado 2021.1 only accepts sbc (Statement/Branch/Condition),
        # fall back cleanly to -cc_type sbc.
        cov_dir = BUILD_DIR / "cov"
        cov_dir.mkdir(parents=True, exist_ok=True)
        cmd_sbct = base_xelab_cmd + [
            "-cc_type",
            "sbc" if '2021.1' in VIVADO_VERSION else "sbct",
            "-cc_dir",
            str(cov_dir),
            "-cc_db",
            SNAPSHOT,
            "-cov_db_dir",
            str(cov_dir),
            "-cov_db_name",
            SNAPSHOT,
        ]
        res = run_cmd(cmd_sbct, cwd=BUILD_DIR, check=False, env=env)
        if res.returncode != 0:
            if not re.search(r'(?:invalid|unsupported|unknown|unrecognized)[^\n]*(?:sbct|cc_type)', res.stdout, re.I):
                raise RuntimeError(res.stdout + res.stderr)
            print("Code-coverage sbct attempt failed; trying supported sbc instrumentation (logs retained).", flush=True)
            cmd_sbc = base_xelab_cmd + [
                "-cc_type",
                "sbc",
                "-cc_dir",
                str(cov_dir),
                "-cc_db",
                SNAPSHOT,
                "-cov_db_dir",
                str(cov_dir),
                "-cov_db_name",
                SNAPSHOT,
            ]
            run_cmd(cmd_sbc, cwd=BUILD_DIR, env=env)
            CODE_COVERAGE = True
        else:
            CODE_COVERAGE = True


def parse_sim_log(log_path: Path):
    """Parse xsim simulation log and return structured status metrics."""
    if not log_path.is_file():
        return {"exists": False}

    content = log_path.read_text(encoding="utf-8", errors="replace")
    lines = content.splitlines()

    uvm_error_count = None
    uvm_fatal_count = None
    error_lines = []
    fatal_lines = []
    pass_banner = False
    fail_banner = False
    sb_neg_mismatch = False
    total_cpu_tx = 0
    sb_summary = None
    cov_summary = None

    for line in lines:
        m_err = re.match(r"^\s*UVM_ERROR\s*:\s*(\d+)\s*$", line)
        if m_err:
            uvm_error_count = int(m_err.group(1))
            continue
        m_fat = re.match(r"^\s*UVM_FATAL\s*:\s*(\d+)\s*$", line)
        if m_fat:
            uvm_fatal_count = int(m_fat.group(1))
            continue

        if re.match(r"^\s*UVM_ERROR\b", line):
            error_lines.append(line)
            if "SB_DATA_MISMATCH" in line:
                sb_neg_mismatch = True
        if (re.match(r"^\s*UVM_FATAL\b", line)
                or re.search(r'^\s*(?:fatal|error)\s*:', line, re.I)
                or re.search(r'\$(?:error|fatal)\b|assertion.*fail', line, re.I)):
            fatal_lines.append(line)

        if "UVM_TEST_PASS" in line:
            pass_banner = True
            m_tx = re.search(r"total_cpu_tx=(\d+)", line)
            if m_tx:
                total_cpu_tx = int(m_tx.group(1))
        if "UVM_TEST_FAIL" in line:
            fail_banner = True
        if "[SB_SUMMARY]" in line and 'Scoreboard Summary:' in line:
            sb_summary = line.strip()
        if "[COV_SUMMARY]" in line and 'Functional Coverage:' in line:
            cov_summary = line.strip()

    return {
        "exists": True,
        "uvm_error_count": uvm_error_count,
        "uvm_fatal_count": uvm_fatal_count,
        "error_lines": error_lines,
        "fatal_lines": fatal_lines,
        "pass_banner": pass_banner,
        "fail_banner": fail_banner,
        "sb_neg_mismatch": sb_neg_mismatch,
        "total_cpu_tx": total_cpu_tx,
        "sb_summary": sb_summary,
        "cov_summary": cov_summary,
    }


def run_single_sim(
    bindir: Path,
    test_name: str,
    seed: int,
    enable_cov: bool,
    neg_test: bool,
    env: dict,
):
    xsim = tool_path(bindir, "xsim")
    tag = f"{test_name}_seed_{seed}" + ("_neg" if neg_test else "")
    sim_log = BUILD_DIR / "logs" / f"{tag}.log"
    sim_log.unlink(missing_ok=True)
    sim_log.parent.mkdir(parents=True, exist_ok=True)

    cmd = [
        xsim,
        SNAPSHOT,
        "--R",
        "--onerror",
        "quit",
        "--sv_seed",
        str(seed),
        "--testplusarg",
        f"UVM_TESTNAME={test_name}",
        "--log",
        str(sim_log),
    ]
    if neg_test:
        cmd.extend(["--testplusarg", "UVM_SCOREBOARD_NEG_TEST"])
    if enable_cov:
        cov_dir = BUILD_DIR / "cov"
        trace_path = BUILD_DIR / 'logs' / (tag + '.trace')
        cmd.extend([
            '--testplusarg', f'CACHE_TRACE={trace_path.as_posix()}',
            "--cov_db_dir",
            str(cov_dir),
            "--cov_db_name",
            tag,
        ])

    t0 = time.monotonic()
    res = run_cmd(cmd, cwd=BUILD_DIR, check=False, env=env)
    elapsed = time.monotonic() - t0
    if res.returncode and res.stdout:
        print(res.stdout, flush=True)
    parsed = parse_sim_log(sim_log)

    if neg_test:
        # Negative test MUST fail: non-zero exit or fatal, UVM_ERROR > 0, SB_DATA_MISMATCH present,
        # and UVM_TEST_PASS absent.
        caught = (
            parsed.get("exists", False)
            and parsed.get("sb_neg_mismatch", False)
            and not parsed.get("pass_banner", False)
            and parsed.get('fail_banner', False)
            and len(parsed.get('error_lines', [])) == 1
            and all('UVM_TEST_FAIL' in line for line in parsed.get('fatal_lines', []))
            and 'Injecting intentional expected_rdata corruption' in sim_log.read_text(errors='replace')
        )
        if not caught:
            tail = "\n".join(sim_log.read_text(encoding="utf-8", errors="replace").splitlines()[-50:])
            raise RuntimeError(
                f"Negative scoreboard test DID NOT fail as expected (return_code={res.returncode}).\nLog tail:\n{tail}"
            )
        print(
            f"PASS negative self-check ({tag}) in {elapsed:.2f}s: "
            f"caught injected mismatch ({parsed['error_lines'][0].strip()})",
            flush=True,
        )
        parsed['simulator_exit_code'] = res.returncode
        parsed['log_sha256'] = hashlib.sha256(sim_log.read_bytes()).hexdigest()
        return parsed

    # Positive test checks: strict zero errors/fatals, returncode == 0, UVM_TEST_PASS present, total_cpu_tx > 0
    reasons = []
    if res.returncode != 0:
        reasons.append(f"non-zero exit code ({res.returncode})")
    if not parsed.get("exists", False):
        reasons.append("missing simulation log")
    else:
        if parsed.get("uvm_error_count") != 0:
            reasons.append(f"UVM_ERROR count is {parsed.get('uvm_error_count')}")
        if parsed.get("uvm_fatal_count") != 0:
            reasons.append(f"UVM_FATAL count is {parsed.get('uvm_fatal_count')}")
        if parsed.get("error_lines"):
            reasons.append(f"found {len(parsed['error_lines'])} UVM_ERROR line(s)")
        if parsed.get("fatal_lines"):
            reasons.append(f"found {len(parsed['fatal_lines'])} fatal/error line(s)")
        if parsed.get("fail_banner"):
            reasons.append("UVM_TEST_FAIL banner printed")
        if not parsed.get("pass_banner"):
            reasons.append("missing UVM_TEST_PASS summary banner")
        if parsed.get("total_cpu_tx", 0) <= 0:
            reasons.append(f"zero CPU transactions verified ({parsed.get('total_cpu_tx')})")
        if not parsed.get('sb_summary') or not parsed.get('cov_summary'):
            reasons.append('missing scoreboard or coverage summary')
        if f'Running test {test_name}...' not in sim_log.read_text(errors='replace'):
            reasons.append('requested test was not launched')

    if reasons:
        tail = ""
        if sim_log.is_file():
            tail = "\n".join(sim_log.read_text(encoding="utf-8", errors="replace").splitlines()[-60:])
        raise RuntimeError(
            f"UVM simulation FAILED for {tag}: {', '.join(reasons)}\nLog ({sim_log}) tail:\n{tail}"
        )

    print(f"PASS {tag} ({elapsed:.2f}s, tx={parsed['total_cpu_tx']})", flush=True)
    if parsed.get("sb_summary"):
        print("  " + parsed["sb_summary"], flush=True)
    if parsed.get("cov_summary"):
        print("  " + parsed["cov_summary"], flush=True)
    parsed['simulator_exit_code'] = res.returncode
    parsed['log_sha256'] = hashlib.sha256(sim_log.read_bytes()).hexdigest()
    if enable_cov and CODE_COVERAGE:
        replay_log = BUILD_DIR / 'logs' / (tag + '_replay.log')
        replay = run_cmd([xsim, 'cache_replay', '--R', '--onerror', 'quit',
                          '--testplusarg', f'CACHE_TRACE={trace_path.as_posix()}',
                          '--log', str(replay_log)], BUILD_DIR, env=env)
        replay_text = replay_log.read_text(errors='replace')
        match = re.search(r'^CACHE_REPLAY_PASS cycles=(\d+)$', replay_text, re.M)
        with trace_path.open() as trace:
            trace_cycles = sum(1 for _ in trace)
        if (not match or int(match[1]) != trace_cycles or
                parse_sim_log(replay_log).get('fatal_lines')):
            raise RuntimeError(f'Checked code-coverage replay failed: {replay_log}')
        parsed['replay_cycles'] = trace_cycles
        parsed['trace_sha256'] = hashlib.sha256(trace_path.read_bytes()).hexdigest()
        # xsim writes to the elaboration-selected code database. Preserve each
        # run before the next simulation overwrites it; never call the last seed
        # a merged code-coverage result.
        source = BUILD_DIR / 'cov' / 'xsim.codeCov' / SNAPSHOT
        if not (source / 'xsim.CCInfo').is_file():
            raise RuntimeError('Missing code-coverage database')
        shutil.copytree(source, BUILD_DIR / 'code_runs' / tag / 'xsim.codeCov' / SNAPSHOT)
    return parsed


def generate_coverage_report(bindir: Path, env: dict):
    xcrg = tool_path(bindir, "xcrg")
    cov_dir = BUILD_DIR / "cov"
    func_covdb = cov_dir / "xsim.covdb"
    code_covdb = cov_dir / "xsim.codeCov"

    report_root = BUILD_DIR / "cov_report"
    if report_root.exists():
        shutil.rmtree(report_root)
    report_root.mkdir(parents=True, exist_ok=True)

    if func_covdb.is_dir():
        func_txt_dir = report_root / "functional_text"
        run_cmd(
            [
                xcrg,
                "-dir",
                str(func_covdb),
                "-report_dir",
                str(func_txt_dir),
                "-report_format",
                "text",
                "-log",
                str(BUILD_DIR / "xcrg_func_text.log"),
            ],
            cwd=BUILD_DIR,
            env=env,
        )
        if not any(p.is_file() and p.stat().st_size for p in func_txt_dir.rglob('*')):
            raise RuntimeError('xcrg produced no functional coverage report')
        print(f"Generated xcrg functional coverage reports under {report_root}", flush=True)
        print(f'Functional report: {func_txt_dir / "xcrg_report.txt"}', flush=True)

    else:
        raise RuntimeError('Missing functional coverage database')

    func_html_dir = report_root / 'functional_html'
    run_cmd([xcrg, '-dir', str(func_covdb), '-report_dir', str(func_html_dir),
             '-report_format', 'html', '-log', str(BUILD_DIR / 'xcrg_func_html.log')],
            cwd=BUILD_DIR, env=env)
    if not any(func_html_dir.rglob('*.html')):
        raise RuntimeError('Missing functional HTML report')

    for run_dir in sorted((BUILD_DIR / 'code_runs').glob('*')):
        cc_html_dir = report_root / 'code' / run_dir.name
        cc_html_dir.parent.mkdir(parents=True, exist_ok=True)
        result = run_cmd(
            [
                xcrg,
                "-cc_dir",
                run_dir.relative_to(BUILD_DIR).as_posix(),
                "-cc_db",
                SNAPSHOT,
                "-cc_report",
                cc_html_dir.relative_to(BUILD_DIR).as_posix(),
                "-log",
                str(BUILD_DIR / (run_dir.name + '_xcrg_cc.log')),
            ],
            cwd=BUILD_DIR,
            check=False,
            env=env,
        )
        if result.returncode:
            known_crashes = (3221225477, 3221226356, 3221226505)
            if (result.returncode & 0xffffffff) not in known_crashes or \
                    'Generating Code Coverage Report' not in result.stdout:
                raise RuntimeError(f'xcrg failed: {result.stdout}')
        metrics = render_summary(cc_html_dir, result.returncode)
        print(f'Cache RTL code metrics: {metrics}', flush=True)
        print(f"Validated code-summary HTML: {cc_html_dir / 'index.html'}", flush=True)


def main():
    global BUILD_DIR, VIVADO_VERSION
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--test",
        default="all",
        choices=("all", *ALL_TESTS),
        help="UVM test name to execute (default: all)",
    )
    parser.add_argument(
        "--seeds",
        type=int,
        default=2,
        help="Number of seeds to run per test (default: 2)",
    )
    parser.add_argument(
        "--seed",
        type=int,
        default=None,
        help="Run a single specific seed",
    )
    parser.add_argument(
        "--cov",
        action="store_true",
        help="Enable functional and code coverage collection and generate xcrg report",
    )
    parser.add_argument(
        "--neg-test",
        action="store_true",
        help="Run the negative scoreboard self-check (+UVM_SCOREBOARD_NEG_TEST) and verify rejection",
    )
    args = parser.parse_args()

    if args.seeds < 1:
        parser.error("--seeds must be >= 1")

    # A unique invocation directory prevents stale snapshots, logs, or coverage
    # from being reused, including when dependency discovery fails.
    BUILD_DIR = BUILD_DIR / (datetime.datetime.now().strftime('%Y%m%d_%H%M%S') + '_' + uuid.uuid4().hex[:8])
    BUILD_DIR.mkdir(parents=True, exist_ok=False)
    source_files = list((ROOT / 'sim/uvm_cache').glob('*.*')) + [
        ROOT / 'rtl/cache/direct_mapped_cache.sv', ROOT / 'formal/protocol_monitor.sv',
        Path(__file__).resolve(), ROOT / 'scripts/cache_coverage_report.py']
    hashes = {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
              for p in source_files if p.is_file()}
    (BUILD_DIR / 'sources.json').write_text(json.dumps(hashes, indent=2), encoding='utf-8')

    bindir = discover_vivado_bin()
    env = os.environ.copy()
    env["PATH"] = str(bindir) + os.pathsep + env.get("PATH", "")
    # xcrg dereferences this variable for HTML assets. A full executable path
    # alone is insufficient and causes a 2021.1 Windows access violation.
    env['XILINX_VIVADO'] = bindir.parent.as_posix()

    print(f"Using Vivado Simulator tools from: {bindir}", flush=True)

    for tool in ('xvlog', 'xelab', 'xsim'):
        version = run_cmd([tool_path(bindir, tool), '--version'], BUILD_DIR, env=env, check=False)
        if 'Vivado Simulator' not in version.stdout:
            raise RuntimeError(f'{tool}: version probe did not identify Vivado Simulator')
        if tool == 'xelab':
            VIVADO_VERSION = version.stdout.strip()
    compile_and_elaborate(bindir, enable_cov=args.cov and not args.neg_test, env=env)

    if args.neg_test:
        neg_target = "cache_smoke_test" if args.test == "all" else args.test
        neg_seed = args.seed if args.seed is not None else 1
        result = run_single_sim(
            bindir=bindir,
            test_name=neg_target,
            seed=neg_seed,
            enable_cov=False,
            neg_test=True,
            env=env,
        )
        (BUILD_DIR / 'negative_result.json').write_text(json.dumps(result, indent=2), encoding='utf-8')
        print("PASS UVM negative scoreboard verification.", flush=True)
        return

    tests = ALL_TESTS if args.test == "all" else (args.test,)
    if args.seed is not None:
        seed_list = [args.seed]
    else:
        seed_list = [
            DEFAULT_SEEDS[i] if i < len(DEFAULT_SEEDS) else (1000 + i * 97)
            for i in range(args.seeds)
        ]

    summary_records = []
    for test_name in tests:
        for seed in seed_list:
            parsed = run_single_sim(
                bindir=bindir,
                test_name=test_name,
                seed=seed,
                enable_cov=args.cov,
                neg_test=False,
                env=env,
            )
            summary_records.append({
                "test": test_name,
                "seed": seed,
                "total_cpu_tx": parsed["total_cpu_tx"],
                "sb_summary": parsed["sb_summary"],
                "cov_summary": parsed["cov_summary"],
                "log_sha256": parsed['log_sha256'],
                "simulator_exit_code": parsed['simulator_exit_code'],
                "replay_cycles": parsed.get('replay_cycles'),
                "trace_sha256": parsed.get('trace_sha256'),
            })

    if args.cov:
        generate_coverage_report(bindir, env=env)

    summary_path = BUILD_DIR / "uvm_regression_summary.json"
    summary_path.write_text(json.dumps(summary_records, indent=2) + "\n", encoding="utf-8")
    if hashes != {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
                  for p in source_files if p.is_file()}:
        summary_path.unlink()
        raise RuntimeError('Sources changed during verification; evidence is invalid')
    (BUILD_DIR / 'coverage_status.json').write_text(json.dumps({
        'functional_report_requested': args.cov, 'code_instrumented': CODE_COVERAGE,
        'code_report_supported': True,
        'vivado': VIVADO_VERSION}, indent=2), encoding='utf-8')
    (BUILD_DIR / 'commands.json').write_text(json.dumps(COMMANDS, indent=2), encoding='utf-8')
    print(
        f"PASS UVM cache regression: {len(summary_records)} run(s) across {len(tests)} test(s) "
        f"and {len(seed_list)} seed(s). Summary: {summary_path}",
        flush=True,
    )


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, ValueError, OSError, subprocess.TimeoutExpired) as error:
        print(f'FAIL: {error}', file=sys.stderr)
        sys.exit(1)
