"""Check the upstream native numeric identity of the first public revision."""
from pathlib import Path
import runpy
import unittest

verify_registration = runpy.run_path(str(Path(__file__).with_name('verify-burn.py')))['verify_registration']


class BurnVersionTests(unittest.TestCase):
    def test_initial_train_uses_arcade_first_build_of_day(self):
        sdk = '8.0.134-forever.1160'
        verify_registration('8.1.3426.61501', sdk)
        with self.assertRaisesRegex(ValueError, 'build-of-day 1'):
            verify_registration('8.1.3426.61502', sdk)

    def test_development_version_is_rejected(self):
        with self.assertRaisesRegex(ValueError, 'registration version'):
            verify_registration('42.42.42.42424', '8.0.134-forever.1160')


if __name__ == '__main__':
    unittest.main()
