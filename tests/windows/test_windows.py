"""Native Windows suite (python standard library only):

    py -3 tests/windows/test_windows.py

The bash suite needs symlinks and executable scripts, so this one covers what
differs on Windows: private files, locks, killing a command whole, the process
chain, paths, the report another machine asks for, the entry points and the
daemon's start, status, stop and resume, against the fake `herdr`. Every test
has a state directory of its own; no real Herdr server is reached. The class
Portable also runs on Linux and macOS (scope `autopilot`).
"""
import base64
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
SCRIPTS = os.path.join(ROOT, 'skills', 'herdr-peers', 'scripts')
HELPER = os.path.join(SCRIPTS, 'herdr_peers.py')
sys.dont_write_bytecode = True
sys.path[:0] = [SCRIPTS, HERE]
for _name in [n for n in os.environ if n.startswith(('HERDR', 'DWP_', 'XDG_'))]:
    del os.environ[_name]
import sitecustomize  # noqa: E402,F401  (the fakes, for this process too)
import autopilot  # noqa: E402
import fleet_report  # noqa: E402
import herdr_peers as H  # noqa: E402

WINDOWS = os.name == 'nt'
if WINDOWS:
    import winport
windows_only = unittest.skipUnless(WINDOWS, 'Windows only')


class Portable(unittest.TestCase):
    """What a daemon on any system must accept from a Windows machine."""

    REPO = 'C:\\work\\repo'

    def pending(self, **changes):
        item = {'plan': 'PLAN_1', 'repo_root': self.REPO, 'plan_dir': self.REPO + '\\.dwp\\plans\\PLAN_1',
                'class': 'open', 'blocker_class': None, 'progress': '0' * 16,
                'state_updated_at': '2026-01-01T00:00:00Z', 'tasks_done': 0, 'tasks_total': 1,
                'current_task': None, 'approved': True, 'began': True, 'tracked': False, 'panes': ['w1:p1'],
                'detail': None}
        return dict(item, **changes)

    def test_windows_report_is_valid_everywhere(self):
        self.assertTrue(fleet_report.valid_pending([self.pending()]))
        self.assertFalse(fleet_report.valid_pending([self.pending(plan_dir='C:\\elsewhere\\PLAN_1')]))
        self.assertTrue(fleet_report.valid_pending(
            [self.pending(repo_root='/r', plan_dir='/r/.dwp/plans/PLAN_1')]))

    def test_paths(self):
        for good in ('/a', 'C:\\a', 'c:/a'):
            self.assertEqual(fleet_report.map_path(good), good)
        for bad in ('a', 'C:a', '\\\\host\\share', 'C:\\a\n', '', None):
            self.assertIsNone(fleet_report.map_path(bad))
        self.assertEqual(fleet_report.clean_path('C:\\a'), 'C:\\a' if WINDOWS else None)
        self.assertEqual(fleet_report.clean_path('//host/share'), None if WINDOWS else '//host/share')
        self.assertEqual(fleet_report.path_name('C:\\x\\repo\\'), 'repo')
        self.assertEqual(fleet_report.path_name('/x/repo/'), 'repo')
        self.assertEqual([H.trim_path(p) for p in ('C:\\a\\', 'C:\\', '/a/')], ['C:\\a', 'C:\\', '/a/'])

    def test_inside_path(self):
        inside = autopilot.inside_path
        self.assertTrue(inside('c:/Work/REPO/src', self.REPO))
        self.assertTrue(inside(self.REPO + '\\', self.REPO))
        self.assertFalse(inside(self.REPO + '2', self.REPO))
        self.assertTrue(inside('/r/a', '/r'))
        self.assertTrue(inside('/r', '/'))
        self.assertFalse(inside('/R/a', '/r'))
        self.assertFalse(inside('/rr', '/r'))

    def test_another_daemons_brain_is_never_touched(self):
        home = 'a1' * 32
        for cwd in ('/s/%s/brain-5lbgma65' % home, 'C:\\s\\%s\\brain-94__m4np' % home,
                    '/s/%s/brain-5lbgma65/' % home):
            self.assertTrue(autopilot.brain_home(cwd), cwd)
        for cwd in (None, 7, '/r', '/s/brain-5lbgma65', '/s/%s/brain-5lbgma65/x' % home,
                    '/s/%s/brain-key-5lbgma65' % home, '/s/%s/brain-5lbgma65\n' % home):
            self.assertFalse(autopilot.brain_home(cwd), cwd)

    def test_a_title_cut_at_a_space_stays_valid(self):
        title = 'x' * (fleet_report.TITLE_MAX - 1) + ' tail'
        cut = fleet_report.clean_text(title)
        self.assertTrue(fleet_report.valid_line(cut, fleet_report.TITLE_MAX), repr(cut[-3:]))

    def test_the_daemon_asks_a_windows_machine_with_py(self):
        calls = []

        class Io(H.AutopilotIO):
            def __init__(self):
                self.saved = {'m1': {'target': 'box'}}
                self.report_source, self.windows = None, set()

        def fake(argv, data, limit, timeout, env=None):
            calls.append((argv, data.decode('utf-8')))
            return 1, b''
        real, H.bounded_run = H.bounded_run, fake
        try:
            io = Io()
            io.plans('m1', {'w1:p1': '/srv/repo'}, None)
            io.plans('m1', {'w1:p1': 'C:\\repo\\'}, None)
            io.plans('m1', {}, None)   # remembered while no agent is there
        finally:
            H.bounded_run = real
        self.assertEqual([c[0][-2:] for c in calls], [['python3', '-'], ['-3', '-'], ['-3', '-']])
        self.assertIn('WINPORT_B64 = None', calls[0][1])
        self.assertIn("WINPORT_B64 = '", calls[1][1])


class Sandbox(unittest.TestCase):
    def setUp(self):
        self.dir = os.path.realpath(tempfile.mkdtemp(prefix='hp-win-'))
        self.addCleanup(shutil.rmtree, self.dir, ignore_errors=True)

    def path(self, *parts):
        return os.path.join(self.dir, *parts)

    def grant_everyone(self, path, access='R'):
        subprocess.run(['icacls', path, '/grant', '*S-1-1-0:(%s)' % access], check=True, stdout=subprocess.DEVNULL)


@windows_only
class Files(Sandbox):
    def test_new_file_is_private_in_an_open_directory(self):
        self.grant_everyone(self.dir, 'OI)(CI)(F')
        with open(self.path('plain'), 'w') as fh:
            fh.write('x')
        fd = winport.open_fd(self.path('plain'), os.O_RDONLY)
        self.assertFalse(winport.trusted(fd, 0o077))
        os.close(fd)
        fd = winport.open_fd(self.path('key'), os.O_WRONLY | os.O_CREAT | os.O_EXCL)
        self.assertTrue(winport.trusted(fd, 0o077))
        os.close(fd)

    def test_trust_follows_the_acl(self):
        path = self.path('log')
        H.write_private(path, '{"launches": []}')
        self.assertEqual(H.read_launch_log(path, bool), [])
        self.grant_everyone(path)
        self.assertIsNone(H.read_launch_log(path, bool), 'readable by everyone')
        fd = winport.open_fd(path, os.O_RDONLY)
        self.assertTrue(winport.trusted(fd, 0o022), 'readable is not writable')
        self.grant_everyone(path, 'W')
        self.assertFalse(winport.trusted(fd, 0o022))
        self.assertTrue(winport.trusted(fd, 0), 'the owner alone')
        os.close(fd)
        winport.make_private(path)
        self.assertEqual(H.read_launch_log(path, bool), [])

    def test_a_file_of_another_owner_is_refused(self):
        system = os.path.join(os.environ['SYSTEMROOT'], 'win.ini')   # SYSTEM's or TrustedInstaller's
        fd = winport.open_fd(system, os.O_RDONLY)
        self.assertFalse(winport.trusted(fd, 0o077))
        os.close(fd)

    def test_links_devices_and_directories_are_not_opened(self):
        for path in ('NUL', self.dir):
            with self.assertRaises(OSError):
                winport.open_fd(path, os.O_RDONLY)
        with open(self.path('target'), 'w') as fh:
            fh.write('keep')
        try:
            os.symlink(self.path('target'), self.path('link'))
        except OSError:
            self.skipTest('this user may not create symlinks')
        for flags in (os.O_RDONLY, os.O_WRONLY | os.O_CREAT | os.O_TRUNC):
            with self.assertRaises(OSError):
                winport.open_fd(self.path('link'), flags)
        with open(self.path('target')) as fh:
            self.assertEqual(fh.read(), 'keep')

    def test_a_junction_is_not_a_private_directory(self):
        os.mkdir(self.path('real'))
        winport.make_private(self.path('real'), directory=True)
        with winport.PrivateDir(self.path('real')) as held:
            self.assertTrue(held.ok)
            with self.assertRaises(OSError):
                os.rename(self.path('real'), self.path('moved'))   # held in place
        subprocess.run(['cmd', '/c', 'mklink', '/J', self.path('junction'), self.path('real')], check=True,
                       stdout=subprocess.DEVNULL)
        with winport.PrivateDir(self.path('junction')) as held:
            self.assertFalse(held.ok)
        with self.assertRaises(H.Stop):
            H.private_dir_windows(self.path('junction'))

    def test_open_flags(self):
        path = self.path('f')
        with self.assertRaises(FileNotFoundError):
            winport.open_fd(path, os.O_RDONLY)
        fd = winport.open_fd(path, os.O_WRONLY | os.O_CREAT | os.O_APPEND)
        os.write(fd, b'one\n')
        with self.assertRaises(FileExistsError):
            winport.open_fd(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL)
        other = winport.open_fd(path, os.O_WRONLY | os.O_APPEND)
        os.write(other, b'two\n')
        os.write(fd, b'three\n')   # after what the other wrote
        os.close(other)
        os.replace(path, self.path('rotated'))   # while it is open
        os.close(fd)
        with open(self.path('rotated'), 'rb') as fh:
            self.assertEqual(fh.read(), b'one\ntwo\nthree\n')
        os.close(winport.open_fd(self.path('rotated'), os.O_WRONLY | os.O_CREAT | os.O_TRUNC))
        self.assertEqual(os.path.getsize(self.path('rotated')), 0)

    def test_handoff_file(self):
        io = H.AutopilotIO.__new__(H.AutopilotIO)
        io.store = type('S', (), {'dir': self.dir})()
        path = io.handoff_path('w1:p1')
        self.assertEqual(io.handoff_check(path), 'absent')
        with open(path, 'w', encoding='utf-8') as fh:
            fh.write('where the work stands')
        self.assertEqual(io.handoff_check(path), 'ok')
        os.link(path, self.path('second'))
        self.assertEqual(io.handoff_check(path), 'refused')
        os.unlink(self.path('second'))
        self.assertEqual(io.handoff_check(path), 'ok')
        self.grant_everyone(os.path.dirname(path), 'F')
        self.assertEqual(io.handoff_check(path), 'refused')


@windows_only
class Processes(Sandbox):
    PY = [sys.executable, '-S', '-c']

    def test_lock_excludes_and_ends_with_its_process(self):
        path = self.path('lock')
        code = ('import sys; sys.path.insert(0, %r); import os, winport, time;'
                'winport.try_lock(winport.open_fd(%r, os.O_RDWR | os.O_CREAT)); print("held", flush=True);'
                'time.sleep(60)') % (SCRIPTS, path)
        child = subprocess.Popen(self.PY + [code], stdout=subprocess.PIPE)
        self.assertEqual(child.stdout.readline().strip(), b'held')
        fd = winport.open_fd(path, os.O_RDWR | os.O_CREAT)
        with self.assertRaises(OSError):
            winport.try_lock(fd)
        child.kill()
        child.wait()
        child.stdout.close()
        deadline = time.time() + 5
        while True:
            try:
                winport.try_lock(fd)
                break
            except OSError:
                self.assertLess(time.time(), deadline)
                time.sleep(0.05)
        winport.unlock(fd)
        os.close(fd)

    def test_run(self):
        echo = 'import sys; sys.stdout.buffer.write(sys.stdin.buffer.read())'
        self.assertEqual(winport.run(self.PY + [echo], b'a\nb', 100, 20), (0, b'a\nb'))
        self.assertEqual(winport.run(self.PY + ['raise SystemExit(3)'], b'', 0, 20), (3, None))
        self.assertEqual(winport.run(self.PY + ['print("x" * 200000)'], None, 1000, 20), (None, None))
        self.assertEqual(winport.run(['no-such-program-here'], b'', 10, 5), (None, None))

    def test_timeout_kills_the_grandchildren(self):
        mark = self.path('alive')
        grandchild = 'import time; time.sleep(4); open(%r, "w").close()' % mark
        code = ('import subprocess, sys, time; subprocess.Popen([sys.executable, "-S", "-c", %r]);'
                'time.sleep(60)') % grandchild
        began = time.time()
        self.assertEqual(winport.run(self.PY + [code], b'', 100, 1.5), (None, None))
        self.assertLess(time.time() - began, 4)
        time.sleep(4.5)
        self.assertFalse(os.path.exists(mark))

    def test_no_program_from_the_current_directory(self):
        shutil.copy(os.path.join(os.environ['SYSTEMROOT'], 'System32', 'whoami.exe'), self.path('planted.exe'))
        code = ('import os, subprocess, sys; sys.path.insert(0, %r); import winport; os.chdir(%r)\n'
                'try: subprocess.run(["planted"])\n'
                'except OSError: sys.exit(7)') % (SCRIPTS, self.dir)
        env = dict((k, v) for k, v in os.environ.items() if k.upper() != 'NODEFAULTCURRENTDIRECTORYINEXEPATH')
        self.assertEqual(subprocess.run(self.PY + [code], env=env, stdout=subprocess.DEVNULL).returncode, 7)

    def test_chain(self):
        table = winport.process_table()
        me = os.getpid()
        self.assertEqual(winport.ancestors(table, me)[:2], [me, os.getppid()])
        # Git Bash's own account is used only when it starts with an ancestor of ours.
        self.assertEqual(winport.full_chain(table, me, '4 %d' % me), winport.ancestors(table, me))
        gone = {me: (0, 'python'), 5: (6, 'bash'), 6: (0, 'claude')}
        self.assertEqual(winport.full_chain(gone, me, '%d 5' % me), [me, 5, 6])

    def test_notify_command_keeps_backslashes(self):
        self.assertEqual(H.command_words(r'C:\x\tell.exe "a b" c'), [r'C:\x\tell.exe', 'a b', 'c'])
        self.assertTrue(H.command_words('cmd /c x')[0].lower().endswith('\\cmd.exe'))


@windows_only
class Daemon(Sandbox):
    def setUp(self):
        super().setUp()
        self.fake = self.path('herdr')
        os.makedirs(os.path.join(self.fake, 'local', 'panes'))
        self.write('machines.json', [])
        self.write('local/agents.json', [
            {'agent': 'claude', 'agent_status': 'working', 'pane_id': 'w1:p1', 'workspace_id': 'w1',
             'tab_id': 'w1:t1', 'terminal_id': 'term_1', 'cwd': self.dir + '\\', 'focused': True}])
        self.env = dict(os.environ, PYTHONPATH=HERE, FAKE_HERDR_DIR=self.fake, HERDR_ENV='1',
                        HERDR_PANE_ID='w1:p1', HERDR_SERVER_ID='fake-win', XDG_STATE_HOME=self.path('state'),
                        USERPROFILE=self.dir, PYTHONDONTWRITEBYTECODE='1')
        self.addCleanup(self.helper, 'autopilot', 'stop')

    def write(self, name, value):
        with open(os.path.join(self.fake, *name.split('/')), 'w', encoding='utf-8') as fh:
            json.dump(value, fh)

    def helper(self, *args, **options):
        return subprocess.run([sys.executable, '-B', HELPER] + list(args), env=options.pop('env', self.env),
                              cwd=self.dir, capture_output=True, encoding='utf-8', timeout=90, **options)

    def files(self):
        return [n for _d, _s, names in os.walk(self.path('state')) for n in names]

    def test_start_status_stop_resume(self):
        out = self.helper('autopilot', 'start', '--resume', '--dry-run', '--loop', '--interval', '15')
        self.assertEqual(out.returncode, 0, out.stderr)
        pid = int(re.search(r'pid (\d+)', out.stdout).group(1))
        self.assertIn('running (pid %d)' % pid, self.helper('autopilot', 'status').stdout)
        self.assertEqual(self.helper('autopilot', 'start').returncode, H.EXIT_POLICY, 'a second one')
        deadline = time.time() + 20
        while 'pass 1:' not in self.helper('autopilot', 'logs').stdout:
            self.assertLess(time.time(), deadline, 'no pass in the log')
            time.sleep(0.3)
        state = self.path('state', 'herdr-peers')
        folder = os.path.join(state, os.listdir(state)[0])
        with winport.PrivateDir(folder) as held:
            self.assertTrue(held.ok)
        with open(os.path.join(folder, 'autopilot-resume.json'), encoding='utf-8') as fh:
            record = fh.read()
        self.assertNotIn('MSYS', record)

        out = self.helper('autopilot', 'stop')
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertIn('stopped (pid %d)' % pid, out.stdout)
        self.assertIn('autopilot: stopped', self.helper('autopilot', 'logs').stdout, 'its own cleanup ran')
        self.assertNotIn('autopilot.pid', self.files())
        self.assertNotIn('autopilot-resume.json', self.files())

        H.write_private(os.path.join(folder, 'autopilot-resume.json'), record)
        out = self.helper('autopilot', 'resume')
        self.assertIn('started in the background', out.stdout, out.stderr)
        self.assertIn('already running', self.helper('autopilot', 'resume').stdout)
        self.assertEqual(self.helper('autopilot', 'stop').returncode, 0)

    def test_a_killed_daemon_does_not_block_the_next(self):
        out = self.helper('autopilot', 'start', '--dry-run')
        pid = int(re.search(r'pid (\d+)', out.stdout).group(1))
        subprocess.run(['taskkill', '/F', '/PID', str(pid)], check=True, stdout=subprocess.DEVNULL)
        time.sleep(0.5)
        self.assertIn('not running', self.helper('autopilot', 'status').stdout)
        self.assertIn('not running', self.helper('autopilot', 'stop').stdout)
        self.assertEqual(self.helper('autopilot', 'start', '--dry-run').returncode, 0)

    def test_a_loop_pass_writes_the_map_and_keys_a_dialog(self):
        shutil.copy(os.path.join(ROOT, 'tests', 'fixtures', 'screens', 'claude__blocked__permission_bash.screen'),
                    os.path.join(self.fake, 'local', 'panes', 'w1_p2.out'))
        agents = [{'agent': 'claude', 'agent_status': s, 'pane_id': p, 'workspace_id': 'w1', 'tab_id': 'w1:t1',
                   'terminal_id': t, 'cwd': self.dir + '\\', 'focused': False}
                  for s, p, t in (('working', 'w1:p1', 'term_1'), ('blocked', 'w1:p2', 'term_2'))]
        self.write('local/agents.json', agents)
        out = self.helper('autopilot', 'run', '--once', '--loop', '--dry-run')
        self.assertIn('would keyed local:w1:p2', out.stdout, out.stderr)
        self.assertNotIn('fleet.json', self.files())
        out = self.helper('autopilot', 'run', '--once', '--loop')
        self.assertEqual(out.returncode, 0, out.stderr)
        with open(os.path.join(self.fake, 'argv.log'), encoding='utf-8') as fh:
            self.assertIn('send-keys', fh.read())
        with open(self.path('state', 'herdr-peers', 'fleet.json'), encoding='utf-8') as fh:
            fleet = json.load(fh)
        self.assertTrue(fleet_report.valid_fleet(fleet))
        self.assertIn(json.dumps(self.dir), json.dumps(fleet))

    def test_stop_in_the_middle_of_a_pass(self):
        self.write('machines.json', [{'id': 'bb22', 'label': 'box', 'target': 'box', 'session': 'default',
                                      'enabled': True, 'selected': False}])
        os.makedirs(os.path.join(self.fake, 'bb22', 'panes'))
        self.write('bb22/agents.json', [])
        os.makedirs(os.path.join(self.fake, 'ssh', 'box'))
        with open(os.path.join(self.fake, 'ssh', 'box', 'mode'), 'w') as fh:
            fh.write('slow')
        env = dict(self.env, HERDR_PEERS_AUTOPILOT_SSH_TIMEOUT='12', FAKE_SSH_SLEEP='60')
        self.assertEqual(self.helper('autopilot', 'start', '--loop', '--dry-run', env=env).returncode, 0)
        deadline = time.time() + 20
        while not os.path.exists(os.path.join(self.fake, 'ssh.log')):   # the report is under way
            self.assertLess(time.time(), deadline)
            time.sleep(0.1)
        out = self.helper('autopilot', 'stop')
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertNotIn('autopilot.pid', self.files())

    def test_brain_launch(self):
        ak = self.path('kit')
        os.mkdir(ak)
        with open(os.path.join(ak, 'ak.cmd'), 'w') as fh:
            fh.write('@"%s" "%s" %%*\n' % (sys.executable, self.path('kit', 'ak.py')))
        with open(os.path.join(ak, 'ak.py'), 'w') as fh:
            fh.write('import json, os, sys\n'
                     'open(os.path.join(os.path.dirname(__file__), "log"), "a").write(" ".join(sys.argv[1:]) + "\\n")\n'
                     'if sys.argv[1] == "pick": print(json.dumps({"schema": "pick-v2", "interface": 1,'
                     ' "qualifies": True, "kind": "claude", "profile": "@a", "launch": {"permissions": "ask",'
                     ' "argv": ["ak", "claude", "@a", "--ask"]}}))\n')
        saved = dict(os.environ)
        self.addCleanup(lambda: (os.environ.clear(), os.environ.update(saved)))
        os.environ.update(self.env, PATH=ak + os.pathsep + os.environ['PATH'])
        store = H.Store()
        store.ensure()
        io = H.AutopilotIO(store, 'w1:p1', 'term_1', None)
        made = io.brain_launch(['claude'], {'claude': 'sonnet'})
        self.assertRegex(made['key'], r'\A[0-9a-f]{32}\Z')
        fd = winport.open_fd(io.brain_keyfile, os.O_RDONLY)
        self.assertTrue(winport.trusted(fd, 0o077))
        self.assertEqual(os.read(fd, 64).decode(), made['key'])
        os.close(fd)
        with open(os.path.join(self.fake, 'argv.log'), encoding='utf-8') as fh:
            calls = [json.loads(line)['argv'] for line in fh]
        path = [a for c in calls for a in c if a.startswith('PATH=')][0]
        self.assertTrue(path.startswith('PATH=%s;' % SCRIPTS), path[:120])
        home = io.brain_home
        io.brain_release('claude', '@a', made['workspace'])
        self.assertFalse(os.path.exists(home))
        self.assertEqual([n for n in self.files() if n.startswith('brain-key')], [])
        with open(os.path.join(ak, 'log')) as fh:
            log = fh.read()
        self.assertIn('--model-for claude=sonnet', log)
        self.assertIn('lease release claude @a', log)

    def test_report_as_another_machine_asks_for_it(self):
        with open(fleet_report.__file__, encoding='utf-8') as fh:
            script = fh.read()
        with open(winport.__file__, 'rb') as fh:
            source = fh.read()
        for name, data in (('WINPORT_B64', source),
                           ('PANES_B64', json.dumps({'w1:p1': self.dir + '\\'}).encode())):
            line = '%s = None  # replaced by the daemon' % name
            self.assertIn(line, script)
            script = script.replace(line, "%s = '%s'  #" % (name, base64.b64encode(data).decode()), 1)
        env = dict(self.env)
        del env['PYTHONPATH']
        out = subprocess.run([sys.executable, '-'], input=script.encode('utf-8'), env=env, cwd=self.dir,
                             capture_output=True, timeout=60)
        self.assertEqual(out.returncode, 0, out.stderr.decode())
        doc = json.loads(out.stdout)
        self.assertTrue(fleet_report.valid_report(doc))
        self.assertEqual([a['pane'] for a in doc['agents']], ['w1:p1'])

    def test_entry_points(self):
        out = subprocess.run([os.path.join(SCRIPTS, 'herdr-peers.cmd'), 'autopilot', 'status'], env=self.env,
                             capture_output=True, encoding='utf-8', timeout=60)
        self.assertIn('not running', out.stdout, out.stderr)
        self.assertEqual(subprocess.run([os.path.join(SCRIPTS, 'herdr-peers.cmd'), 'nonsense'], env=self.env,
                                        capture_output=True, timeout=60).returncode, 2)
        bash = os.path.join(os.environ.get('PROGRAMFILES', ''), 'Git', 'bin', 'bash.exe')
        if not os.path.exists(bash):
            self.skipTest('Git Bash is not installed')
        out = subprocess.run([bash, os.path.join(SCRIPTS, 'herdr-peers').replace('\\', '/'), 'autopilot', 'status'],
                             env=self.env, capture_output=True, encoding='utf-8', timeout=60)
        self.assertIn('not running', out.stdout, out.stderr)
        script = os.path.join(SCRIPTS, 'herdr-peers').replace('\\', '/')
        self.write('local/agents.json', [
            {'agent': 'claude', 'agent_status': 'idle', 'pane_id': p, 'workspace_id': 'w1', 'tab_id': 'w1:t1',
             'terminal_id': 'term_' + p[-1], 'cwd': self.dir, 'focused': False} for p in ('w1:p1', 'w1:p2')])
        out = subprocess.run([bash, script, 'ask', 'local:w1:p2', '/compact is a word — sí'], env=self.env,
                             capture_output=True, encoding='utf-8', timeout=60)
        self.assertEqual(out.returncode, 0, out.stderr)
        with open(os.path.join(self.fake, 'local', 'panes', 'w1_p2.last'), encoding='utf-8') as fh:
            self.assertIn('/compact is a word — sí', fh.read())


if __name__ == '__main__':
    unittest.main()
