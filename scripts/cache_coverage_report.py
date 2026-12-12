"""Validate xcrg's complete file-summary table and render a self-contained report.

Vivado 2021.1 Windows can crash later while rendering source-detail pages. Only
the already completed summary is recovered; missing line/branch details are not
invented. This is not a coverage-database decoder.
"""
from html.parser import HTMLParser
import html
import json
from pathlib import Path


class FileTable(HTMLParser):
    def __init__(self):
        super().__init__()
        self.active = False
        self.closed = False
        self.cell = None
        self.row = []
        self.rows = []

    def handle_starttag(self, tag, attrs):
        if tag == 'table' and dict(attrs).get('class') == 'fileInfosTable':
            self.active = True
        if self.active and tag == 'tr':
            self.row = []
        if self.active and tag == 'td':
            self.cell = ''

    def handle_data(self, data):
        if self.cell is not None:
            self.cell += data

    def handle_endtag(self, tag):
        if self.active and tag == 'td':
            self.row.append(self.cell.strip())
            self.cell = None
        if self.active and tag == 'tr':
            self.rows.append(self.row)
        if self.active and tag == 'table':
            self.active = False
            self.closed = True


def read_dut_summary(text):
    parser = FileTable()
    parser.feed(text)
    if not parser.closed or not text.rstrip().endswith('</html>'):
        raise ValueError('Incomplete xcrg file-summary document')
    rows = [r for r in parser.rows if len(r) == 9 and
            r[1].replace('\\', '/').endswith('/rtl/cache/direct_mapped_cache.sv')]
    if len(rows) != 1:
        raise ValueError('Expected exactly one cache RTL summary row')
    r = rows[0]
    if int(r[2]) != 1 or int(r[3]) != 1 or int(r[6]) <= 0:
        raise ValueError('Invalid cache module/instance/statement counts')
    scores = [float(r[i]) for i in (4, 7, 8)]
    if any(not 0 <= score <= 100 for score in scores):
        raise ValueError('Invalid coverage percentage')
    return dict(source=r[1], statements=int(r[6]), lines=int(r[5]),
                statement_percent=scores[0], branch_percent=scores[1],
                condition_percent=scores[2])


def render_summary(directory: Path, native_exit_code: int):
    metrics = read_dut_summary((directory / 'files.html').read_text(errors='replace'))
    metrics['native_xcrg_exit_code'] = native_exit_code
    metrics['scope'] = 'Unchanged cache RTL, cycle-checked replay of a passing UVM run'
    metrics['detail_report_complete'] = native_exit_code == 0
    (directory / 'summary.json').write_text(json.dumps(metrics, indent=2), encoding='utf-8')
    rows = ''.join(f'<tr><th>{html.escape(key)}</th><td>{html.escape(str(value))}</td></tr>'
                   for key, value in metrics.items())
    (directory / 'index.html').write_text(
        '<!doctype html><html><meta charset="utf-8"><title>Cache RTL code coverage</title>'
        '<h1>Cache RTL code coverage</h1><p>File-summary metrics from xcrg. '
        'Each test/seed is reported separately, not merged. '
        'If native_xcrg_exit_code is nonzero, native source-detail rendering failed; '
        'this report recovers only the validated complete summary table.</p>'
        f'<table border="1">{rows}</table></html>', encoding='utf-8')
    return metrics
