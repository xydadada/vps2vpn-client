from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parent


class ScreenRedaction(unittest.TestCase):
    @unittest.skipUnless(shutil.which('java'), 'needs a JDK')
    def test_android_screen_redactor_on_the_host_jvm(self):
        with tempfile.TemporaryDirectory() as directory:
            source = ROOT / 'driver/src/androidTest/java/com/vps2vpn/testlab/Redaction.java'
            addresses = ROOT / 'driver/src/main/java/com/vps2vpn/testlab/AddressRedactor.java'
            compile_result = subprocess.run(
                ['java', '--module', 'jdk.compiler/com.sun.tools.javac.Main',
                 '-source', '17', '-target', '17', '-d', directory, str(source),
                 str(addresses), str(ROOT / 'tests/RedactionTest.java')],
                capture_output=True, text=True,
            )
            self.assertEqual(compile_result.returncode, 0, compile_result.stderr)
            result = subprocess.run(
                ['java', '-cp', directory, 'com.vps2vpn.testlab.RedactionTest',
                 str(ROOT / 'address_redaction_cases.tsv')],
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('54 redaction cases passed', result.stdout)


if __name__ == '__main__':
    unittest.main()
