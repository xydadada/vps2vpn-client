from pathlib import Path
import runpy
import unittest


verify = runpy.run_path(str(Path(__file__).resolve().parents[1] / 'scripts' / 'android_handover.py'))['verify']


class HandoverReportTest(unittest.TestCase):
    def setUp(self):
        self.lines = ['com.vps2vpn.testlab.ConnectTest:PASS  the app opened']
        for rnd, samples in enumerate((6, 1, 1), 1):
            for sample in range(1, samples + 1):
                self.receipt(f'round {rnd} sample {sample}:')
                if rnd == sample == 1:
                    self.receipt('background')
                    self.receipt('resumed')
        for label in ('Wi-Fi before handover', 'emulated mobile data', 'Wi-Fi after handover',
                      'reconnected after revocation'):
            self.receipt(label)
        self.lines += ['PASS  handover, revocation and recovery completed', '', 'OK (1 test)']

    def receipt(self, label):
        self.lines.append(f'PASS  {label} request and marked 204 confirmed')

    def test_complete_run(self):
        verify('\r\n'.join(self.lines))

    def test_fourteen_lines_do_not_prove_each_stage(self):
        for index in range(1, 15):
            lines = self.lines.copy()
            lines[index] = lines[1 + index % 14]
            with self.subTest(index=index), self.assertRaises(ValueError):
                verify('\n'.join(lines))

    def test_reject_missing_recovery_or_junit_and_extra_receipts(self):
        for lines in (self.lines[:-1], self.lines[:-3] + self.lines[-1:], self.lines + [self.lines[1]],
                      self.lines[:14] + self.lines[15:]):
            with self.assertRaises(ValueError):
                verify('\n'.join(lines))
