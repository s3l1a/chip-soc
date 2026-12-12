"""Portable log-parser checks only; these do not execute or validate UVM RTL."""
import tempfile
from pathlib import Path
import unittest

from run_uvm import parse_sim_log
from cache_coverage_report import read_dut_summary


class LogChecks(unittest.TestCase):
    def parse(self, text):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'simulation.log'
            path.write_text(text, encoding='utf-8')
            return parse_sim_log(path)

    def test_empty_is_not_completion(self):
        result = self.parse('')
        self.assertFalse(result['pass_banner'])
        self.assertIsNone(result['uvm_error_count'])

    def test_zero_summary_is_not_an_error(self):
        result = self.parse('UVM_ERROR : 0\nUVM_FATAL : 0\n')
        self.assertEqual(result['uvm_error_count'], 0)
        self.assertEqual(result['fatal_lines'], [])
        self.assertEqual(result['error_lines'], [])
        self.assertFalse(result['pass_banner'])

    def test_pass_does_not_hide_assertions(self):
        for failure in ('Error: response changed', 'Fatal: watchdog',
                        'ERROR: [XSIM] failed', 'Assertion p_req failed', '$error protocol'):
            with self.subTest(failure=failure):
                result = self.parse('UVM_TEST_PASS total_cpu_tx=10\n' + failure)
                self.assertTrue(result['pass_banner'])
                self.assertTrue(result['fatal_lines'])

    def test_mismatch_and_positive_count(self):
        result = self.parse('UVM_ERROR cache.sv(1) [SB_DATA_MISMATCH] incorrect read\n'
                            'UVM_ERROR : 1\nUVM_FATAL : 0\nUVM_TEST_FAIL\n')
        self.assertTrue(result['sb_neg_mismatch'])
        self.assertEqual(result['uvm_error_count'], 1)
        self.assertEqual(len(result['error_lines']), 1)
        self.assertFalse(result['pass_banner'])

    def test_report_id_counts_do_not_replace_metrics(self):
        result = self.parse('UVM_INFO [SB_SUMMARY] Scoreboard Summary: total_cpu_tx=10\n'
                            '[SB_SUMMARY] 1\nUVM_TEST_PASS total_cpu_tx=10\n')
        self.assertIn('total_cpu_tx=10', result['sb_summary'])
        self.assertEqual(result['total_cpu_tx'], 10)


class CoverageChecks(unittest.TestCase):
    def document(self, score='91.1'):
        cells = ['1', 'F:/chip/rtl/cache/direct_mapped_cache.sv', '1', '1',
                 score, '86', '90', '82.6', '63.1']
        return ("<html><table class='fileInfosTable'><tr>" +
                ''.join('<td>' + c + '</td>' for c in cells) + '</tr></table></html>')

    def test_complete_vendor_summary(self):
        result = read_dut_summary(self.document())
        self.assertEqual(result['statements'], 90)
        self.assertEqual(result['statement_percent'], 91.1)

    def test_truncation_rejected(self):
        with self.assertRaises(ValueError):
            read_dut_summary(self.document().replace('</table>', ''))

    def test_invalid_percentage_rejected(self):
        for score in ('nan', '101', '-1'):
            with self.subTest(score=score), self.assertRaises(ValueError):
                read_dut_summary(self.document(score))


if __name__ == '__main__':
    unittest.main()
