"""Run one check with a fresh log and machine-readable execution evidence."""
import argparse
import datetime
import hashlib
import json
from pathlib import Path
import platform
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--name", required=True)
    parser.add_argument("--out", type=Path, default=ROOT / "build/evidence")
    parser.add_argument("--cwd", type=Path, default=ROOT)
    parser.add_argument("--timeout", type=float, default=3600)
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    command = args.command
    if command[:1] == ["--"]:
        command = command[1:]
    if not command or Path(args.name).name != args.name:
        parser.error("provide a command and a filename-only check name")
    args.out.mkdir(parents=True, exist_ok=True)
    log = args.out / (args.name + ".log")
    manifest = args.out / (args.name + ".json")
    manifest.unlink(missing_ok=True)
    git = ["git", "-c", f"safe.directory={ROOT.as_posix()}", "-c", "core.safecrlf=false"]
    def identity(*options):
        return subprocess.check_output(git + list(options), cwd=ROOT, text=True).strip()
    record = dict(command=command, cwd=str(args.cwd.resolve()),
                  revision=identity("rev-parse", "HEAD"),
                  working_tree=identity("status", "--short"),
                  diff_sha256=hashlib.sha256(subprocess.check_output(
                      git + ["diff", "HEAD"], cwd=ROOT)).hexdigest(),
                  python=sys.version, platform=platform.platform(),
                  started=datetime.datetime.now(datetime.timezone.utc).isoformat())
    paths = subprocess.check_output(git + ['ls-files', '-z', '--cached', '--others',
                                          '--exclude-standard'], cwd=ROOT).decode().split('\0')
    record['source_sha256'] = {
        path: hashlib.sha256((ROOT / path).read_bytes()).hexdigest()
        for path in sorted(set(paths)) if path and (ROOT / path).is_file()
    }
    started = time.monotonic()
    with log.open("w", encoding="utf-8") as output:
        try:
            result = subprocess.run(command, cwd=args.cwd, stdout=output,
                                    stderr=subprocess.STDOUT, timeout=args.timeout)
            record.update(exit_code=result.returncode,
                          status="PASS" if result.returncode == 0 else "FAIL")
        except FileNotFoundError as error:
            output.write(str(error))
            record.update(exit_code=None, status="NOT RUN", reason=str(error))
        except subprocess.TimeoutExpired:
            record.update(exit_code=None, status="TIMEOUT")
    record.update(duration_seconds=round(time.monotonic() - started, 3),
                  log=str(log), log_sha256=hashlib.sha256(log.read_bytes()).hexdigest())
    manifest.write_text(json.dumps(record, indent=2) + "\n", encoding="utf-8")
    print(f"{args.name}: {record['status']}; {record['duration_seconds']}s; {log}")
    return 0 if record["status"] == "PASS" else 1


if __name__ == "__main__":
    sys.exit(main())
