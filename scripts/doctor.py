"""Probe verification tools without installing dependencies or running project tests."""
import importlib.metadata
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import run


def candidates(name):
    """Return PATH and documented portable locations in preferred order."""
    found = shutil.which(name)
    if found:
        return [found]
    if os.name != 'nt':
        return []
    paths = []
    if name in ('iverilog', 'vvp'):
        paths.extend((run.TOOLS/'iverilog-v14/bin'/f'{name}.exe',
                      run.TOOLS/'oss-cad-suite/bin'/f'{name}.exe',
                      run.ROOT/'.tools/iverilog/bin'/f'{name}.exe'))
    elif name == 'verilator':
        paths.extend((run.TOOLS/'oss-cad-suite/bin/verilator_bin.exe',
                      run.TOOLS/'oss-cad-suite/bin/verilator.exe'))
    elif name == 'make':
        paths.append(run.TOOLS/'winlibs-gcc15/mingw64/bin/mingw32-make.exe')
        paths.append(run.TOOLS/'oss-cad-suite/bin/make.exe')
    elif name == 'gcc':
        paths.append(run.TOOLS/'winlibs-gcc15/mingw64/bin/gcc.exe')
    elif name in ('g++', 'yosys', 'sby', 'z3', 'vivado'):
        if name == 'vivado':
            for variable in ('VIVADO', 'XILINX_VIVADO'):
                root = os.environ.get(variable)
                if root:
                    candidate = Path(root)
                    paths.extend((candidate, candidate/'bin/vivado.bat', candidate/'bin/vivado.exe'))
        else:
            paths.append(run.TOOLS/'oss-cad-suite/bin'/f'{name}.exe')
    return [str(path) for path in paths if path.is_file()]


def locate(name):
    found = candidates(name)
    return found[0] if found else None


def tool_environment(executable):
    env = os.environ.copy()
    bindir = Path(executable).resolve().parent
    toolroot = bindir.parent
    if toolroot.name.lower() in ('oss-cad-suite', 'iverilog-v14'):
        prefix = [str(path) for path in (bindir, toolroot/'lib') if path.is_dir()]
        env['PATH'] = os.pathsep.join(prefix + [env.get('PATH', '')])
    if os.name == 'nt' and toolroot.name.lower() == 'oss-cad-suite':
        env['VERILATOR_ROOT'] = str(toolroot/'share/verilator').replace('\\', '/')
        gccbin = run.TOOLS/'winlibs-gcc15/mingw64/bin'
        if gccbin.is_dir():
            env['PATH'] = env['PATH'] + os.pathsep + str(gccbin)
        make = locate('make')
        if make:
            env['MAKE'] = make
        git_tools = Path('C:/Program Files/Git/usr/bin')
        if git_tools.is_dir():
            env['PATH'] = str(git_tools) + os.pathsep + env['PATH']
    return env


def invoke(command, env=None, timeout=30):
    try:
        result = subprocess.run(command, shell=isinstance(command, str),
                                capture_output=True, text=True, env=env, timeout=timeout)
        output = (result.stdout + result.stderr).strip()
        if len(output) > 1600:
            output = output[:800] + '\n... output shortened ...\n' + output[-800:]
        return {'exit_code': result.returncode, 'output': output,
                'passed': result.returncode == 0}
    except (OSError, subprocess.TimeoutExpired) as error:
        return {'passed': False, 'error': str(error)}


def version_probe(name, executable):
    flag = '-V' if name in ('iverilog', 'vvp', 'yosys') else \
        '-version' if name in ('vivado', 'z3') else '--version'
    command = [executable, flag]
    if executable.lower().endswith(('.bat', '.cmd')):
        command = subprocess.list2cmdline([executable, flag])
    result = invoke(command, tool_environment(executable), timeout=30)
    if "Failed to open" in result.get('output', ''):
        result['passed'] = False
    return result


def smoke_icarus(iverilog, vvp):
    env = tool_environment(iverilog)
    source = "module doctor_smoke; initial begin $display(\"PASS doctor_icarus\"); $finish; end endmodule\n"
    with tempfile.TemporaryDirectory(prefix='chip-doctor-') as directory:
        root = Path(directory)
        sv, image = root/'doctor_smoke.sv', root/'doctor_smoke.vvp'
        sv.write_text(source, encoding='ascii')
        compile_result = invoke([iverilog, '-g2012', '-s', 'doctor_smoke', '-o', str(image), str(sv)], env)
        if not compile_result['passed']:
            return {'passed': False, 'stage': 'compile', **compile_result}
        run_result = invoke([vvp, str(image)], tool_environment(vvp))
        run_result['passed'] = run_result['passed'] and 'PASS doctor_icarus' in run_result.get('output', '')
        return {'passed': run_result['passed'], 'stage': 'run', **run_result}


def smoke_verilator(executable):
    env = tool_environment(executable)
    source = "module doctor_smoke; initial begin $display(\"PASS doctor_verilator\"); $finish; end endmodule\n"
    with tempfile.TemporaryDirectory(prefix='chip-doctor-') as directory:
        root = Path(directory)
        sv, mdir = root/'doctor_smoke.sv', root/'obj'
        sv.write_text(source, encoding='ascii')
        command = [executable, '--binary', '--timing', '--assert', '--top-module',
                   'doctor_smoke', '--Mdir', str(mdir), '-j', '2']
        if os.name == 'nt':
            command.extend(['-CFLAGS', '-std=c++20', '-MAKEFLAGS', 'SHELL=sh PYTHON3=python3'])
        command.append(str(sv))
        compile_result = invoke(command, env, timeout=180)
        if not compile_result['passed']:
            return {'passed': False, 'stage': 'compile', **compile_result}
        binary = mdir/('Vdoctor_smoke.exe' if os.name == 'nt' else 'Vdoctor_smoke')
        run_result = invoke([str(binary)], env, timeout=30)
        run_result['passed'] = run_result['passed'] and 'PASS doctor_verilator' in run_result.get('output', '')
        return {'passed': run_result['passed'], 'stage': 'run', **run_result}


def smoke_compiler(executable, flags=()):
    with tempfile.TemporaryDirectory(prefix='chip-doctor-') as directory:
        root = Path(directory)
        source, output = root/'probe.c', root/'probe.o'
        source.write_text('#include <stdlib.h>\nint probe(void) { return EXIT_SUCCESS; }\n', encoding='ascii')
        return invoke([executable, *flags, '-c', str(source), '-o', str(output)],
                      tool_environment(executable), timeout=45)


def smoke_make(executable):
    with tempfile.TemporaryDirectory(prefix='chip-doctor-') as directory:
        root = Path(directory)
        makefile = root/'Makefile'
        makefile.write_text('.PHONY: all\nall:\n\t@echo PASS doctor_make\n', encoding='ascii')
        result = invoke([executable, '-f', str(makefile), 'all'],
                        tool_environment(executable), timeout=30)
        result['passed'] = result['passed'] and 'PASS doctor_make' in result.get('output', '')
        return result


def probe_tool(name, executable, smoke=None):
    entry = {'executable': executable, 'status': 'NOT FOUND'}
    if not executable:
        return entry
    version = version_probe(name, executable)
    entry['version_probe'] = version
    if not version['passed']:
        entry['status'] = 'BROKEN'
        return entry
    entry['version'] = version.get('output', '').splitlines()[0] if version.get('output') else 'version probe passed'
    if smoke is None:
        entry.update(status='VERSION ONLY', functional_probe='not run')
        return entry
    result = smoke()
    entry['functional_probe'] = result
    entry['status'] = 'PASS' if result['passed'] else 'BROKEN'
    return entry


def cross_compiler():
    prefix = os.environ.get('CROSS')
    if prefix:
        executable = shutil.which(prefix + 'gcc')
        if executable:
            return prefix, executable
        candidate = Path(prefix + 'gcc')
        if candidate.is_file():
            return prefix, str(candidate)
        return prefix, None
    for candidate in ('riscv-none-elf-', 'riscv32-unknown-elf-', 'riscv64-unknown-elf-'):
        executable = shutil.which(candidate + 'gcc')
        if executable:
            return candidate, executable
    if os.name == 'nt' and os.environ.get('APPDATA'):
        path = Path(os.environ['APPDATA'])/'xPacks/@xpack-dev-tools/riscv-none-elf-gcc/15.2.0-1.1/.content/bin/riscv-none-elf-gcc.exe'
        if path.is_file():
            return str(path)[:-7], str(path)
    return None, None


def main():
    names = ('git', 'iverilog', 'vvp', 'verilator', 'yosys', 'sby', 'z3', 'gcc', 'make', 'vivado')
    executables = {name: locate(name) for name in names}
    report = {'python': sys.version, 'tools': {}, 'packages': {}, 'configuration':
              {name: os.environ.get(name) for name in ('CC', 'CROSS', 'MAKE', 'CHIP_TOOL_DIR')}}

    icarus = None
    if executables['iverilog'] and executables['vvp']:
        icarus = smoke_icarus(executables['iverilog'], executables['vvp'])
    for name in names:
        smoke = None
        if name in ('iverilog', 'vvp') and icarus is not None:
            smoke = lambda result=icarus: result
        elif name == 'verilator':
            smoke = lambda executable=executables[name]: smoke_verilator(executable)
        elif name == 'yosys':
            smoke = lambda executable=executables[name]: invoke(
                [executable, '-Q', '-p', 'plugin -i slang; help read_slang'],
                tool_environment(executable), timeout=45)
        elif name == 'gcc':
            smoke = lambda executable=executables[name]: smoke_compiler(executable)
        elif name == 'make':
            smoke = lambda executable=executables[name]: smoke_make(executable)
        report['tools'][name] = probe_tool(name, executables[name], smoke)

    prefix, cross = cross_compiler()
    report['tools']['riscv-gcc'] = probe_tool(
        'riscv-gcc', cross,
        (lambda executable=cross: smoke_compiler(
            executable, ('-march=rv32im_zicsr_zifencei', '-mabi=ilp32'))) if cross else None)
    report['tools']['riscv-gcc']['prefix'] = prefix

    report['capabilities'] = {
        'rtl_unit_simulation': report['tools']['iverilog']['status'] == 'PASS' and report['tools']['vvp']['status'] == 'PASS',
        'verilator_simulation': report['tools']['verilator']['status'] == 'PASS',
        'xc7_yosys_assessment': report['tools']['yosys']['status'] == 'PASS',
        'riscv_firmware_compilation': report['tools']['riscv-gcc']['status'] == 'PASS',
    }
    report['readiness'] = 'READY' if all(report['capabilities'].values()) else 'BLOCKED'
    for name in ('pyslang', 'unicorn', 'yowasp-yosys', 'z3-solver'):
        try:
            report['packages'][name] = importlib.metadata.version(name)
        except importlib.metadata.PackageNotFoundError:
            report['packages'][name] = 'NOT INSTALLED'
    print(json.dumps(report, indent=2))


if __name__ == '__main__':
    main()
