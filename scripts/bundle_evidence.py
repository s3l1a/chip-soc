"""Bundle local audit evidence without firmware, tool binaries or WAD assets."""
import argparse
import hashlib
import json
from pathlib import Path
import zipfile

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, default=ROOT / 'build/audit-evidence.zip')
    args = parser.parse_args()
    paths = set((ROOT / 'build/evidence').glob('*.json'))
    paths.update((ROOT / 'build/evidence').glob('*.log'))
    paths.update((ROOT / 'build').glob('audit-*.log'))
    for directory in ('audit-six-final', 'audit-extended', 'audit-extended-100', 'audit-vivado-release'):
        paths.update((ROOT / 'build/emulator' / directory).glob('*'))
    paths.update((ROOT / 'build/soc').glob('doom_final_a_*.ppm'))
    paths.update((ROOT / 'build/soc').glob('doom_final_b_*.ppm'))
    paths.update((ROOT / 'build/soc').glob('doom_final_a.log'))
    paths.update((ROOT / 'build/soc').glob('doom_final_b.log'))
    paths.update((ROOT / 'build/soc').glob('vivado_audit_a_*.ppm'))
    paths.update((ROOT / 'build/soc').glob('vivado_audit_b_*.ppm'))
    paths.update((ROOT / 'build/soc').glob('vivado_audit_a.log'))
    paths.update((ROOT / 'build/soc').glob('vivado_audit_b.log'))
    paths.update((ROOT / 'build/soc').glob('verify_diagnostic*'))
    paths.update((ROOT / 'build/emulator/audit-release-six').glob('*'))
    paths.update((ROOT / 'build/emulator/audit-release-extended').glob('*'))
    paths.update((ROOT / 'build/emulator/audit-memory-profile-final').glob('*.json'))
    paths.add(ROOT / 'build/emulator/vivado-doom-reference.json')
    paths.update((ROOT / 'docs').glob('doom-hashes.json'))
    paths.update((ROOT / 'docs').glob('audit-2026-12.md'))
    paths.update((ROOT).glob('STATUS.md'))
    paths.update((ROOT / 'build/vivado').glob('*'))
    paths.update((ROOT / 'build/synth').glob('*'))
    for pattern in ('*.trace', '*.golden', '*.hex', '*.events', '*.json'):
        paths.update((ROOT / 'build/verification').rglob(pattern))
    paths.update((ROOT / 'external/isa/build').glob('*.json'))
    paths.add(ROOT / 'external/isa/build/arch-rv32-I-jalr-01/build.log')
    paths.update((ROOT / 'external/isa/build-jalr-compat').glob('*.json'))
    paths.add(ROOT / 'external/isa/build-jalr-compat/arch-rv32-I-jalr-01/build.log')
    paths.add(ROOT / 'external/isa/build-jalr-compat/arch-rv32-I-jalr-01/signature-427296003.txt')
    for job in ('divider', 'bus_arbiter', 'peripherals_fifo'):
        for task in ('prove', 'cover'):
            directory = ROOT / 'formal' / f'{job}_{task}'
            paths.update(directory.rglob('*.log'))
            paths.update(directory.rglob('*.vcd'))
            paths.update(directory.rglob('status'))
    paths = sorted(path for path in paths if path.is_file())
    paths = [path for path in paths if path.name not in ('evidence-bundle.log', 'evidence-bundle.json')]
    if not paths:
        parser.error('no evidence found; execute checks first')
    manifest = {path.relative_to(ROOT).as_posix(): hashlib.sha256(path.read_bytes()).hexdigest()
                for path in paths}
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(args.output, 'w', compression=zipfile.ZIP_DEFLATED) as archive:
        for path in paths:
            archive.write(path, path.relative_to(ROOT).as_posix())
        archive.writestr('SHA256.json', json.dumps(manifest, indent=2) + '\n')
    print(f'{args.output}: {len(paths)} files; SHA256 {hashlib.sha256(args.output.read_bytes()).hexdigest()}')


if __name__ == '__main__':
    main()
