"""Loaded by every Python the Windows suite starts (PYTHONPATH): Windows cannot
run the extensionless fakes, so `herdr` and `ssh` become `python <fake>`. The
real programs are never reached."""
import os
import subprocess
import sys

FAKES = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'fakes')
_init = subprocess.Popen.__init__


def _faked(self, args, *rest, **options):
    if isinstance(args, (list, tuple)) and args and args[0] in ('herdr', 'ssh'):
        args = [sys.executable, '-X', 'utf8', os.path.join(FAKES, args[0])] + list(args[1:])
    return _init(self, args, *rest, **options)


if subprocess.Popen.__init__ is not _faked:
    subprocess.Popen.__init__ = _faked
