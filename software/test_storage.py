"""Compile and execute the real storage parser with a native C compiler."""
import os
import argparse
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--cc', nargs='+', help='compiler command, e.g. --cc zig cc')
    parser.add_argument('--wad', type=Path, help='also validate a packed CHWAD001 image')
    args = parser.parse_args()
    compiler = os.environ.get("CC") or shutil.which("cc") or shutil.which("gcc")
    if compiler and Path(compiler).stem.lower() == 'zig':
        compiler_command = [compiler, 'cc']
    else:
        compiler_command = [compiler] if compiler else None
    command = args.cc or (compiler_command if compiler_command else
                          [shutil.which("zig"), "cc"] if shutil.which("zig") else None)
    if not command:
        raise SystemExit("MISSING native C compiler: set CC to its executable. Test NOT RUN.")
    output = ROOT / "build/native" / ("test_storage.exe" if os.name == "nt" else "test_storage")
    output.parent.mkdir(parents=True, exist_ok=True)
    output.unlink(missing_ok=True)
    subprocess.run([*command, "-std=c11", "-Wall", "-Wextra", "-Werror", "-UNDEBUG",
                    "-Ifirmware", "software/test_storage.c", "firmware/storage.c",
                    "-o", str(output)], cwd=ROOT, check=True)
    subprocess.run([str(output), *([str(args.wad.resolve())] if args.wad else [])], cwd=ROOT, check=True)


if __name__ == "__main__":
    main()
