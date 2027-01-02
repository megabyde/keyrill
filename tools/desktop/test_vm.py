"""Test VM lifetime and fail-closed input guards without touching a desktop."""

import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "native/macos/tests"))
import focus_guest
import focus_vm


class DesktopTest(unittest.TestCase):
    def test_refuse_host(self):
        with patch.object(focus_guest, "output") as output:
            with self.assertRaises(RuntimeError):
                focus_guest.main()
            output.assert_not_called()

    def test_vm_lifetime(self):
        for desktop in (True, False):
            with self.subTest(desktop=desktop), tempfile.TemporaryDirectory() as directory:
                archive = Path(directory) / "candidate.zip"
                archive.write_bytes(b"fixture")
                args = ["verify"] + (["--desktop"] if desktop else []) + [str(archive)]
                with patch.object(sys, "argv", args), patch.dict(os.environ), \
                     patch("shutil.which", return_value="tart"), \
                     patch("subprocess.run") as run, \
                     patch.object(focus_vm, "run_guest", side_effect=TimeoutError) as guest:
                    with self.assertRaises(TimeoutError):
                        focus_vm.main()
                    vm, share = guest.call_args.args
                    commands = [call.args[0] for call in run.call_args_list]
                    self.assertEqual(commands[-1], ["tart", "delete", vm])
                    self.assertFalse(share.exists())
                    self.assertEqual(any(c[0] == "xcrun" for c in commands), desktop)


if __name__ == "__main__":
    unittest.main()
