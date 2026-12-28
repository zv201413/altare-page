"""补丁迁移、重复应用和上游结构变化的回归检查，无额外依赖。"""
import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
PATCH = ROOT / 'patch-novnc.py'
spec = importlib.util.spec_from_file_location('patch', PATCH)
patch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(patch)


class PatchTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.base = Path(self.tmp.name)
        (self.base / 'app').mkdir()
        (self.base / 'core').mkdir()
        self.html = self.base / 'vnc.html'
        self.ui = self.base / 'app/ui.js'
        self.rfb = self.base / 'core/rfb.js'
        self.html.write_text('import UI from "./app/ui.js";')
        self.ui.write_text('import RFB from "../core/rfb.js";\nconst UI = {};\nexport default UI;\n')
        self.rfb.write_text('class RFB {\n    clipboardPasteFrom(text) {\n    }\n    request() {\n' + 'RFB.messages.extendedClipboardProvide(this._sock, [extendedClipboardFormatText], [this._clipboardText]);\n    }\n}\n')
        self.addCleanup(self.tmp.cleanup)

    def run_patch(self):
        return subprocess.run(['python3', str(PATCH), str(self.base)], capture_output=True, text=True)

    def test_repeat_has_identical_contents(self):
        self.assertEqual(self.run_patch().returncode, 0)
        before = [p.read_text() for p in (self.html, self.ui, self.rfb)]
        self.assertEqual(self.run_patch().returncode, 0)
        self.assertEqual(before, [p.read_text() for p in (self.html, self.ui, self.rfb)])
        self.assertEqual(self.rfb.read_text().count('clipboardPasteFromUTF8(text)'), 1)

    def test_migrates_v10_without_removing_other_code(self):
        self.html.write_text('import UI from "./app/ui.js?v=10";')
        self.ui.write_text(self.ui.read_text().replace('../core/rfb.js', '../core/rfb.js?v=10') +
                           '\n// ===== CLIPBOARD-DIRECT-V10 one-step paste =====\nold();\n'
                           '// ===== /CLIPBOARD-DIRECT-V10 =====\n// user note\n')
        self.assertEqual(self.run_patch().returncode, 0)
        self.assertNotIn('CLIPBOARD-DIRECT-V10', self.ui.read_text())
        self.assertIn('// user note', self.ui.read_text())
        self.assertIn('ui.js?v=12', self.html.read_text())

    def test_unknown_upstream_does_not_partially_patch(self):
        self.rfb.write_text('class RFB {}')
        before = [p.read_text() for p in (self.html, self.ui, self.rfb)]
        result = self.run_patch()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('anchor missing', result.stderr)
        self.assertEqual(before, [p.read_text() for p in (self.html, self.ui, self.rfb)])

    def test_incomplete_old_injection_is_rejected(self):
        self.ui.write_text(self.ui.read_text() + '// ===== CLIPBOARD-DIRECT-V10 broken')
        self.assertNotEqual(self.run_patch().returncode, 0)

    def test_single_quoted_versioned_imports(self):
        self.html.write_text("import UI from './app/ui.js?v=9';")
        self.assertEqual(self.run_patch().returncode, 0)
        self.assertIn("'./app/ui.js?v=12'", self.html.read_text())


if __name__ == '__main__':
    unittest.main()
