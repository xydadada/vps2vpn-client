import runpy
import unittest
from pathlib import Path


helpers = runpy.run_path(str(Path(__file__).with_name('android_tap.py')))
target = helpers['target']
first_run = helpers['first_run']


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


class FirstRunTest(unittest.TestCase):
    def state(self, checked, enabled, lang='en'):
        label, agree = ('我已阅读并理解此声明', '同意') if lang == 'zh' else (
            'I have read and understand this statement', 'Agree')
        xml = (f'<hierarchy><node package="app" content-desc="{label}" bounds="[16,508][304,572]">'
               f'<node package="app" checkable="true" checked="{checked}" bounds="[256,516][304,564]"/>'
               f'</node><node package="app" text="{agree}" enabled="{enabled}" bounds="[166,580][304,628]"/>'
               '</hierarchy>')
        return first_run(xml, 'app')

    def test_missed_tap_and_delayed_enable(self):
        for lang in ['en', 'zh']:
            for _ in range(2):
                self.assertEqual(self.state('false', 'false', lang), ('tick', 280, 540))
            self.assertEqual(self.state('true', 'false', lang), ('wait',))
            self.assertEqual(self.state('false', 'true', lang), ('wait',))
            self.assertEqual(self.state('true', 'true', lang), ('agree', 235, 604))

    def test_require_the_app_home_before_sending_a_link(self):
        for label, paste in [('Import', 'Paste from clipboard'), ('导入', '粘贴'), ('Import', 'Paste')]:
            xml = (f'<hierarchy><node package="app" text="{label}"/>'
                   f'<node package="app" content-desc="{paste}"/></hierarchy>')
            self.assertEqual(first_run(xml, 'app'), ('home',))
            self.assertEqual(first_run(xml, 'elsewhere'), ('wait',))
        for xml in ['<node', '<node package="app" text="Import"/>', '<node package="app" text="Agree"/>']:
            self.assertEqual(first_run(xml, 'app'), ('wait',))


if __name__ == '__main__':
    unittest.main()
