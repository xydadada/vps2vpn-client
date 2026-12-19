import runpy
import unittest
from pathlib import Path


target = runpy.run_path(str(Path(__file__).with_name('android_tap.py')))['target']


class AndroidTapTest(unittest.TestCase):
    def confirm(self, nodes):
        return target('<hierarchy>' + nodes + '</hierarchy>', '^(import|导入)$', '^(import subscription|导入订阅)$')

    def test_dialog_title_required_even_with_an_import_button_on_home(self):
        button = '<node content-desc="Import" bounds="[40,60][80,120]"/>'
        self.assertIsNone(self.confirm(button))
        self.assertEqual(self.confirm('<node text="Import subscription"/>' + button), (60, 90))

    def test_chinese_disabled_and_empty_targets_are_skipped(self):
        self.assertEqual(self.confirm(
            '<node content-desc="导入订阅"/><node text="导入" enabled="false" bounds="[0,0][4,4]"/>'
            '<node text="导入" bounds="[0,0][0,0]"/><node text="取消" bounds="[0,0][4,4]"/>'
            '<node text="导入" content-desc="导入" bounds="[20,30][50,60]"/>'), (35, 45))

    def test_incomplete_dump_and_non_actions_are_ignored(self):
        self.assertIsNone(target('<node', 'Connect'))
        self.assertIsNone(target('<node text="Connected" bounds="[1,2][3,4]"/>', '^connect$'))


if __name__ == '__main__':
    unittest.main()
