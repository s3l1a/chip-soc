"""Regressions for fresh simulation evidence and failed simulator runs."""
import argparse
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
import subprocess

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import run


class SimulationEvidenceTests(unittest.TestCase):
    def test_windows_tool_search_prefers_complete_portable_icarus(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            portable = root / 'chip-tools/iverilog-v14/bin/iverilog.exe'
            bundled = root / 'repo/.tools/iverilog/bin/iverilog.exe'
            portable.parent.mkdir(parents=True)
            bundled.parent.mkdir(parents=True)
            portable.touch()
            bundled.touch()
            with patch.object(run, 'ROOT', root / 'repo'), \
                 patch.object(run, 'TOOLS', root / 'chip-tools'):
                self.assertEqual(run.portable_candidates('iverilog'), [
                    portable, root / 'chip-tools/oss-cad-suite/bin/iverilog.exe', bundled])

    def test_success_requires_and_reports_fresh_capture(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            out = root / 'build/soc'
            args = argparse.Namespace(engine='iverilog', no_build=True,
                                      firmware='test.mem', frames=1, cycles=10,
                                      prefix='test', wad=None)
            def fresh_capture(command, **kwargs):
                capture = out / 'test_1.ppm'
                capture.parent.mkdir(parents=True, exist_ok=True)
                capture.write_bytes(b'new frame')
                kwargs['stdout'].write('SOC_CAPTURE frame=1\nPASS tb_soc\n')
                return subprocess.CompletedProcess(command, 0)
            with patch.object(run, 'ROOT', root), patch.object(run, 'find', return_value='vvp'), \
                 patch.object(run.subprocess, 'run', side_effect=fresh_capture):
                run.soc(args)
            self.assertEqual((out / 'test_1.ppm').read_bytes(), b'new frame')
            self.assertIn('PASS tb_soc', (out / 'test.log').read_text())

    def test_synthesis_dependency_failure_clears_old_success(self):
        script = Path(__file__).resolve().parents[1] / 'scripts/synth_yosys.py'
        with tempfile.TemporaryDirectory() as directory:
            old = Path(directory) / 'resources.json'
            old.write_text('{"timing_closed": false}')
            result = subprocess.run([sys.executable, str(script), '--out', directory,
                                     '--yosys', str(Path(directory) / 'missing-yosys')],
                                    capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('Yosys executable does not exist', result.stderr)
            self.assertFalse(old.exists())

    def test_stale_capture_cannot_satisfy_success(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            out = root / 'build/soc'
            out.mkdir(parents=True)
            stale = out / 'test_1.ppm'
            stale.write_bytes(b'old frame')
            unrelated = out / 'test_other_1.ppm'
            unrelated.write_bytes(b'other run')
            args = argparse.Namespace(engine='iverilog', no_build=True,
                                      firmware='test.mem', frames=1, cycles=10,
                                      prefix='test', wad=None)
            def no_capture(command, **kwargs):
                kwargs['stdout'].write('PASS tb_soc\n')
                return subprocess.CompletedProcess(command, 0)
            with patch.object(run, 'ROOT', root), patch.object(run, 'find', return_value='vvp'), \
                 patch.object(run.subprocess, 'run', side_effect=no_capture):
                with self.assertRaisesRegex(RuntimeError, 'did not capture frame 1'):
                    run.soc(args)
            self.assertFalse(stale.exists())
            self.assertTrue(unrelated.exists())

    def test_prefix_rejects_path_and_glob(self):
        for prefix in ('../escape', '*', 'nested/run', ''):
            with self.subTest(prefix=prefix), self.assertRaises(ValueError):
                run.soc(argparse.Namespace(prefix=prefix))


if __name__ == '__main__':
    unittest.main()
