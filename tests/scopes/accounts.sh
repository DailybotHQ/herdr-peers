# shellcheck shell=bash
# Part of scope `autopilot` (sourced by autopilot.sh): accounts and usage. The
# machine report asks coding-agents-kit once (`ak ps --json`, sessions-v1 — a
# fixed argv, bounded, validated whole) which account each agent runs on and
# its cached usage; a missing, older, slow or hostile kit gives no account and
# never fails the report. The map carries the account, the copy left on other
# machines drops the profile name, and `fleet` prints it.

AC_SCRIPTS="$ROOT/skills/herdr-peers/scripts"
AC_FAKE="$ROOT/tests/fakes/agentkit/ak"

# --- the report reads sessions-v1 -----------------------------------------------------------
new_world accounts
run python3 - "$AC_SCRIPTS" "$AC_FAKE" "$WORK" <<'PY'
import json, os, sys, time
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import fleet_report as F

fake, work = sys.argv[2], sys.argv[3]
base_path = os.environ['PATH']
bindir, akdir, home, root = [os.path.join(work, n) for n in ('bin', 'ak', 'home', 'state')]
for d in (bindir, akdir, home, root):
    os.makedirs(d)
os.symlink(fake, os.path.join(bindir, 'ak'))
os.environ.update(FAKE_AK_DIR=akdir, HOME=home, PATH=bindir + os.pathsep + base_path)
PANES = {'w1:p1': '/work', 'w1:p2': '/work', 'w2:p1': '/other'}
PS, LOG = os.path.join(akdir, 'ps.json'), os.path.join(akdir, 'argv.log')

def session(pane, **kw):
    s = {'pid': 4242, 'mode': 'interactive', 'kind': 'claude', 'cli': 'claude', 'provider': None,
         'profile': '@work', 'cwd': '/work', 'started_at': '2026-11-28T10:00:00Z', 'posture': 'ask',
         'herdr_pane': pane,
         'capacity': {'verdict': 'low', 'headroom_pct': 12, 'resets_at': '2026-11-28T15:00:00+00:00',
                      'age_s': 40}}
    s.update(kw)
    return s
def doc(*sessions, **kw):
    return dict({'schema': 'sessions-v1', 'interface': 1, 'generated_at': '2026-11-28T10:05:00Z',
                 'sessions': list(sessions)}, **kw)
def put(value):
    with open(PS, 'w') as fh:
        fh.write(value if isinstance(value, str) else json.dumps(value))
def calls():
    try:
        return open(LOG).read().splitlines()
    except OSError:
        return []
def accounts_of(panes=PANES):
    rep = F.report(panes, root=root)
    assert F.valid_report(rep), rep
    assert rep['state'] == 'ok' and sorted(a['pane'] for a in rep['agents']) == sorted(panes)
    return dict((a['pane'], a['account']) for a in rep['agents'])
NONE = dict((p, None) for p in PANES)

# a session per pane: the account, with the kit's cached reading; unknown keys are ignored
put(doc(session('w1:p1', future_field={'x': 1}),
        session('w1:p2', kind='codex-xai', provider='xai', profile='@default', posture='auto', capacity=None),
        session(None, profile='@elsewhere'),               # not in a Herdr pane: skipped
        session('w9:p9', profile='@gone'),                 # a pane this report does not list
        new_top_level_key=True))
got = accounts_of()
assert got['w1:p1'] == {'kind': 'claude', 'profile': '@work', 'provider': None, 'posture': 'ask',
                        'verdict': 'low', 'headroom_pct': 12, 'resets_at': '2026-11-28T15:00:00Z',
                        'age_s': 40, 'cli': 'claude', 'pid_verified': False}, got['w1:p1']
assert got['w1:p2'] == {'kind': 'codex-xai', 'profile': '@default', 'provider': 'xai', 'posture': 'auto',
                        'verdict': None, 'headroom_pct': None, 'resets_at': None, 'age_s': None,
                        'cli': 'claude', 'pid_verified': False}, got['w1:p2']
assert got['w2:p1'] is None, 'a pane with no session has no account: unknown'
# one fixed argv, once per report
assert calls() == ['ps --json'], calls()
accounts_of()
assert calls() == ['ps --json'] * 2, calls()
assert F.AK_PS_ARGV == ('ps', '--json') and F.AK_TIMEOUT == 10 and F.MAX_AK_BYTES == 256 * 1024
# a report with no pane to describe asks nothing
os.remove(LOG)
assert F.report({}, root=root)['agents'] == [] and calls() == []

# two sessions for one pane: the later start wins, whatever their order
old, new = session('w1:p1', profile='@old'), session('w1:p1', profile='@new', started_at='2026-11-28T11:00:00.250Z')
for pair in ((old, new), (new, old)):
    put(doc(*pair))
    assert accounts_of()['w1:p1']['profile'] == '@new', pair
# every verdict; a fraction of a percent; no reset time; a reading with fractional seconds
for verdict in F.VERDICTS:
    put(doc(session('w1:p1', capacity={'verdict': verdict, 'headroom_pct': None, 'resets_at': None, 'age_s': 0})))
    assert accounts_of()['w1:p1']['verdict'] == verdict
put(doc(session('w1:p1', capacity={'verdict': 'ok', 'headroom_pct': 33.5, 'resets_at': '2026-11-28T15:00:00.123Z', 'age_s': 7})))
assert accounts_of()['w1:p1']['headroom_pct'] == 33.5 and accounts_of()['w1:p1']['resets_at'] == '2026-11-28T15:00:00Z'
# exactly the caps are read
put(doc(*[session(None) for _ in range(F.MAX_SESSIONS - 1)] + [session('w1:p1')]))
assert os.path.getsize(PS) <= F.MAX_AK_BYTES and accounts_of()['w1:p1'] is not None

# anything that is not valid sessions-v1 gives no account at all — also for the
# sessions that were well formed — and never fails the report
good = session('w1:p2', profile='@fine')
def cap(**kw):
    return session('w1:p1', capacity=dict({'verdict': 'ok', 'headroom_pct': 50, 'resets_at': None, 'age_s': 1}, **kw))
bad_docs = {
    'another schema': doc(good, schema='sessions-v2'),
    'no schema': {'sessions': [good]},
    'a schema that is not a string': doc(good, schema=['sessions-v1']),
    'not an object': [good],
    'sessions not a list': doc(sessions={'w1:p1': good}),
    'too many sessions': doc(*[session(None) for _ in range(F.MAX_SESSIONS + 1)]),
    'not JSON': 'agentkit: usage: ak ps\n',
    'empty': '',
    'a session that is not an object': doc(good, 'w1:p1'),
    'a control character in a profile': doc(good, session('w1:p1', profile='@wo\x1b[31mrk')),
    'a newline after a profile': doc(good, session('w1:p1', profile='@work\n')),
    'an option-shaped profile': doc(good, session('w1:p1', profile='--dangerously-skip')),
    'an option-shaped kind': doc(good, session('w1:p1', kind='-rf')),
    'an over-long profile': doc(good, session('w1:p1', profile='@' + 'a' * 65)),
    'an over-long kind': doc(good, session('w1:p1', kind='c' * 33)),
    'a profile without @': doc(good, session('w1:p1', profile='work')),
    'a profile that is not a string': doc(good, session('w1:p1', profile=None)),
    'an upper-case kind': doc(good, session('w1:p1', kind='Claude')),
    'a provider with a space': doc(good, session('w1:p1', provider='x ai')),
    'a pane id that is not one': doc(good, session('w1:p1; rm -rf ~')),
    'a pane id that is a number': doc(good, session(7)),
    'an unknown posture': doc(good, session('w1:p1', posture='yolo')),
    'a posture that is a list': doc(good, session('w1:p1', posture=['ask'])),
    'a start that is not a time': doc(good, session('w1:p1', started_at='yesterday')),
    'a start in another zone': doc(good, session('w1:p1', started_at='2026-11-28T10:00:00+02:00')),
    'no start': doc(good, session('w1:p1', started_at=None)),
    'a capacity that is not an object': doc(good, session('w1:p1', capacity='low')),
    'an unknown verdict': doc(good, cap(verdict='fine')),
    'a verdict that is a list': doc(good, cap(verdict=['ok'])),
    'a share above 100': doc(good, cap(headroom_pct=101)),
    'a negative share': doc(good, cap(headroom_pct=-1)),
    'a share that is a boolean': doc(good, cap(headroom_pct=True)),
    'a share that is a string': doc(good, cap(headroom_pct='50')),
    'a reset that is not a time': doc(good, cap(resets_at='soon')),
    'a negative age': doc(good, cap(age_s=-1)),
    'an age that is a boolean': doc(good, cap(age_s=True)),
    'an age that is a fraction': doc(good, cap(age_s=1.5)),
    'no age': doc(good, cap(age_s=None)),
    'a share that is not a number at all': json.dumps(doc(good, cap(headroom_pct=0))).replace('"headroom_pct": 0', '"headroom_pct": NaN'),
    'nesting past the parser': '[' * 100000,
    'bytes that are not UTF-8': None,
}
for name, value in sorted(bad_docs.items()):
    if value is None:
        with open(PS, 'wb') as fh:
            fh.write(b'{"schema": "sessions-v1", "sessions": [], "x": "\xff\xfe"}')
    else:
        put(value)
    assert accounts_of() == NONE, name
# oversized: valid JSON one byte over the cap is refused; the same answer under it is read
body = json.dumps(doc(session('w1:p1')))
put(body + ' ' * (F.MAX_AK_BYTES - len(body)))
assert accounts_of()['w1:p1'] is not None, 'an answer of exactly the cap is read'
put(body + ' ' * (F.MAX_AK_BYTES - len(body) + 1))
assert accounts_of() == NONE, 'one byte over the cap'
put(body + ' ' * (8 * F.MAX_AK_BYTES))
assert accounts_of() == NONE, 'a flood'

# an `ak` without `ps` (an older kit), a failing one, a slow one
put(doc(session('w1:p1')))
os.remove(PS)
os.remove(LOG)
assert accounts_of() == NONE and calls() == ['ps --json'], 'an older kit: asked once, exit 2, no account'
put(doc(session('w1:p1')))
with open(os.path.join(akdir, 'ps-sleep'), 'w') as fh:
    fh.write('30')
F.AK_TIMEOUT = 1
began = time.time()
assert accounts_of() == NONE, 'a slow kit'
assert time.time() - began < 10, 'the report does not wait for a slow kit past its timeout'
F.AK_TIMEOUT = 10
os.remove(os.path.join(akdir, 'ps-sleep'))
assert accounts_of()['w1:p1'] is not None, '(the kit answers again)'
# a kit that answers and then fails is not believed
script = os.path.join(bindir, 'ak')
os.remove(script)
with open(script, 'w') as fh:
    fh.write('#!/bin/sh\ncat "$FAKE_AK_DIR/ps.json"\nexit 3\n')
os.chmod(script, 0o755)
assert accounts_of() == NONE, 'a non-zero exit'
# the kit gets no input: a kit that reads its standard input sees the end at once
with open(script, 'w') as fh:
    fh.write('#!/bin/sh\ncat >/dev/null\ncat "$FAKE_AK_DIR/ps.json"\n')
assert accounts_of()['w1:p1'] is not None, 'standard input is empty'

# no `ak` on PATH: none; `~/.local/bin/ak` is used when it is an executable regular file
os.remove(script)
os.environ['PATH'] = base_path
assert F.find_ak() is None and accounts_of() == NONE, 'a machine without the kit'
local_bin = os.path.join(home, '.local', 'bin')
os.makedirs(local_bin)
with open(os.path.join(local_bin, 'ak'), 'w') as fh:
    fh.write('#!/bin/sh\ncat "$FAKE_AK_DIR/ps.json"\n')
assert F.find_ak() is None and accounts_of() == NONE, 'a file that is not executable is not run'
os.chmod(os.path.join(local_bin, 'ak'), 0o755)
assert F.find_ak() == os.path.join(local_bin, 'ak') and accounts_of()['w1:p1']['profile'] == '@work'
os.remove(os.path.join(local_bin, 'ak'))
os.mkdir(os.path.join(local_bin, 'ak'))
assert F.find_ak() is None and accounts_of() == NONE, 'a directory named ak is not run'

# nothing about the kit may raise out of the report
saved = F.run_bounded
def boom(*a, **k):
    raise RuntimeError('x')
F.run_bounded = boom
os.rmdir(os.path.join(local_bin, 'ak')); os.symlink(fake, os.path.join(local_bin, 'ak'))
assert accounts_of() == NONE
F.run_bounded = saved

# valid_report: no `account` key (an older report) is accepted, a malformed one refused
acct = {'kind': 'claude', 'profile': '@work', 'provider': None, 'posture': 'ask', 'verdict': 'critical',
        'headroom_pct': 4, 'resets_at': '2026-11-28T15:00:00Z', 'age_s': 30, 'cli': 'claude',
        'pid_verified': True}
def with_account(value, drop=False):
    rep = {'schema': 'herdr-peers/plans-v1', 'state': 'ok', 'plans': [], 'agents': [
        {'pane': 'w1:p1', 'cwd': '/a', 'repo_root': None, 'branch': None, 'account': value}]}
    if drop:
        del rep['agents'][0]['account']
    return rep
assert F.valid_report(with_account(None, drop=True)), 'an older report has no account key'
assert F.valid_report(with_account(None)) and F.valid_report(with_account(acct))
assert F.valid_report(with_account(dict(acct, verdict=None, headroom_pct=None, resets_at=None, age_s=None)))
assert F.valid_report(with_account(dict(acct, profile=None))), 'a report made for another machine names no profile'
for name, value in (('not an object', '@work'), ('a list', [acct]), ('an empty object', {}),
                    ('an extra key', dict(acct, token='x')),
                    ('no cli key', dict((k, v) for k, v in acct.items() if k != 'cli')),
                    ('a cli that is not one', dict(acct, cli='--x')),
                    ('a verification that is not a boolean', dict(acct, pid_verified='yes')),
                    ('an option-shaped profile', dict(acct, profile='--x')),
                    ('a control character', dict(acct, profile='@a\x1b')),
                    ('an over-long profile', dict(acct, profile='@' + 'a' * 65)),
                    ('a bad kind', dict(acct, kind='Claude Code')), ('a bad provider', dict(acct, provider='-x')),
                    ('a bad posture', dict(acct, posture='bypass')), ('a bad verdict', dict(acct, verdict='red')),
                    ('a verdict that is a list', dict(acct, verdict=['ok'])),
                    ('a share out of range', dict(acct, headroom_pct=250)),
                    ('a boolean share', dict(acct, headroom_pct=False)),
                    ('a reset that was not normalised', dict(acct, resets_at='2026-11-28T15:00:00+00:00')),
                    ('a negative age', dict(acct, age_s=-5)), ('a boolean age', dict(acct, age_s=True)),
                    ('a verdict without an age', dict(acct, age_s=None)),
                    ('a share without a verdict', dict(acct, verdict=None, resets_at=None, age_s=None))):
    assert not F.valid_report(with_account(value)), name
print('ok')
PY
assert_rc "the report reads each agent's account from ak ps --json, bounded and validated whole" 0
assert_eq "(scripted account checks ran to their end)" "ok" "$OUT"

# The report module stays self-contained with the kit in it: sent as text to `python3 -`,
# from another directory, it answers with the accounts.
AC_BIN="$WORK/pathbin"; mkdir -p "$AC_BIN" "$WORK/ak2" "$WORK/empty"
ln -s "$AC_FAKE" "$AC_BIN/ak"
cat >"$WORK/ak2/ps.json" <<'JSON'
{"schema": "sessions-v1", "interface": 1, "generated_at": "2026-11-28T10:05:00Z", "sessions": [
 {"pid": 11, "mode": "interactive", "kind": "claude", "cli": "claude", "provider": null, "profile": "@work",
  "cwd": "/work", "started_at": "2026-11-28T10:00:00Z", "posture": "ask", "herdr_pane": "w1:p1",
  "capacity": {"verdict": "critical", "headroom_pct": 4, "resets_at": "2026-11-28T15:00:00Z", "age_s": 30}},
 {"pid": 12, "mode": "interactive", "kind": "codex", "cli": "codex", "provider": null, "profile": "@default",
  "cwd": "/work", "started_at": "2026-11-28T10:00:00Z", "posture": "auto", "herdr_pane": "w1:p2",
  "capacity": {"verdict": "ok", "headroom_pct": 61, "resets_at": null, "age_s": 900}}]}
JSON
AC_PANES=$(printf '%s' '{"w1:p1": "/work"}' | base64 | tr -d '\n')
run sh -c 'cd "$1" && sed "s|^PANES_B64 = None|PANES_B64 = \"$2\"|" "$3" | env PATH="$4:$PATH" FAKE_AK_DIR="$5" python3 -' \
  sh "$WORK/empty" "$AC_PANES" "$AC_SCRIPTS/fleet_report.py" "$AC_BIN" "$WORK/ak2"
assert_rc "the report runs as python3 - on a machine with nothing installed" 0
assert_contains "and carries the account of the pane it was given" "$OUT" '"verdict": "critical"'
assert_contains "without its profile name: that stays on the machine that holds it" "$OUT" '"profile": null'
assert_not_contains "(the name is nowhere in the report)" "$OUT" '@work'
assert_eq "the report module imports nothing from the helper" "0" \
  "$(grep -cE '^(import|from) +(herdr_peers|autopilot|brain|debate|fleet_ui)' "$AC_SCRIPTS/fleet_report.py")"

# Through the helper: `plans --json` carries the accounts and validates against plans-v1.
run env PATH="$AC_BIN:$PATH" FAKE_AK_DIR="$WORK/ak2" "$HELPER" plans --json
assert_rc "plans --json with a kit that answers exits 0" 0
printf '%s\n' "$OUT" >"$WORK/plans-accounts.json"
assert_contains "an agent's account is in the report" "$OUT" '"verdict": "critical"'
run python3 "$ROOT/tests/tools/validate_records.py" --doc "$ROOT/docs/schema/plans-v1.json" "$WORK/plans-accounts.json"
assert_rc "a report with accounts validates against plans-v1" 0
run "$HELPER" plans --json
assert_rc "plans --json without a kit exits 0" 0
assert_not_contains "and names no account" "$OUT" '"profile"'
printf '%s\n' "$OUT" >"$WORK/plans-none.json"
run python3 "$ROOT/tests/tools/validate_records.py" --doc "$ROOT/docs/schema/plans-v1.json" "$WORK/plans-none.json"
assert_rc "a report without accounts validates against plans-v1" 0

# --- the map carries the account; the copy left on other machines drops the profile name -------
run python3 - "$AC_SCRIPTS" <<'PY'
import json, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import autopilot, fleet_report, herdr_peers
now = [1000.0]
ACCT = {'kind': 'claude', 'profile': '@work', 'provider': 'bedrock', 'posture': 'ask', 'verdict': 'low',
        'headroom_pct': 12, 'resets_at': '2026-11-28T15:00:00Z', 'age_s': 40}
class IO(object):
    self_machine = None
    def __init__(self): self.saved, self.sent, self.fleets = None, [], {}
    def sources(self): return ['local', 'far']
    def agents(self, m): return [{'pane': p, 'state': 'working', 'agent': 'claude', 'seq': 1, 'turn': 1,
                                  'you': False, 'cwd': '/r', 'title': 't'} for p in ('w1:p2', 'w1:p3', 'w1:p4')]
    def read(self, m, p): return ''
    def state(self, m, p): return 'working'
    def keys(self, *a): self.sent.append(a); return True
    def prompt(self, m, p, t): self.sent.append((p, t)); return True
    def record(self, *a, **k): pass
    def warn(self, a, e): raise e
    def label(self, m): return m
    def identity(self): return {}
    def plans(self, m, panes, fleet_text):
        self.fleets[m] = fleet_text
        return 'ok', {'plans': [], 'queues': [], 'agents': [
            {'pane': 'w1:p2', 'cwd': '/r', 'repo_root': '/r', 'branch': 'main', 'account': dict(ACCT)},
            {'pane': 'w1:p3', 'cwd': '/r', 'repo_root': '/r', 'branch': 'main', 'account': None},
            {'pane': 'w1:p4', 'cwd': '/r', 'repo_root': '/r', 'branch': 'main'}]}   # an older report
    def save_fleet(self, t): self.saved = t
    def load_fleet(self): return None
    def event(self, e, dry): pass
io = IO()
ap = autopilot.Autopilot(io, clock=lambda: now[0], sleep=lambda s: None, confirm=0, loop=True, grace=0)
ap.run_pass()
fleet = json.loads(io.saved)
assert fleet_report.valid_fleet(fleet)
for m in fleet['machines']:
    rows = dict((a['pane'], a) for a in m['agents'])
    assert rows['w1:p2']['account'] == ACCT, (m['machine'], rows['w1:p2'])
    assert rows['w1:p3']['account'] is None and rows['w1:p4']['account'] is None, rows
# the copy handed to other machines: every account without its profile name, the rest kept
now[0] += 400
ap.run_pass()
sent = [t for t in io.fleets.values() if t]
assert sent, 'a later pass hands the machines the map'
for text in sent:
    assert '@work' not in text, 'no profile name leaves the daemon machine'
    copy = json.loads(text)
    assert fleet_report.valid_fleet(copy)
    for m in copy['machines']:
        rows = dict((a['pane'], a) for a in m['agents'])
        assert rows['w1:p2']['account'] == dict(ACCT, profile=None), rows['w1:p2']
        assert rows['w1:p3']['account'] is None and rows['w1:p4']['account'] is None
        assert rows['w1:p2']['title'] is None and rows['w1:p2']['cwd'] is None
body = {'schema': 'herdr-peers/fleet-v1', 'daemon': {}, 'machines': [{'machine': 'local', 'label': 'x', 'plans': [], 'agents': [
    {'pane': 'w1:p1', 'account': dict(ACCT)}, {'pane': 'w1:p2', 'account': None}, {'pane': 'w1:p3'},
    {'pane': 'w1:p4', 'account': 'not an object'}]}]}
agents = autopilot.remote_copy(body)['machines'][0]['agents']
assert [a['account'] for a in agents] == [dict(ACCT, profile=None), None, None, None], agents
assert body['machines'][0]['agents'][0]['account']['profile'] == '@work', "the daemon's own map is not changed"
# the daemon's own map keeps every field; nothing about an account is acted on in this pass
assert io.sent == [], io.sent

# `fleet` text: the account beside the agent, every value printable
ph = herdr_peers.account_phrase
assert ph(None) == '' and ph('x') == '' and ph([]) == ''
assert ph(ACCT) == '  [account @work low 12% left resets 2026-11-28T15:00:00Z]', ph(ACCT)
assert ph(dict(ACCT, verdict='ok', resets_at=None)) == '  [account @work 12% left]'
assert ph(dict(ACCT, profile=None, verdict='critical', headroom_pct=4, resets_at=None)) == '  [account critical 4% left]'
assert ph(dict(ACCT, age_s=601, resets_at=None)) == '  [account @work low 12% left old reading]'
assert ph(dict(ACCT, age_s=600, resets_at=None)) == '  [account @work low 12% left]', 'ten minutes is still fresh'
assert ph(dict(ACCT, verdict=None, headroom_pct=None, resets_at=None, age_s=None)) == '  [account @work no reading]'
evil = 'x\x1b[2J\x07‮​' + 'y' * 300
for bad in (dict(ACCT, profile=evil), dict(ACCT, verdict=evil), dict(ACCT, resets_at=evil),
            dict(ACCT, headroom_pct=evil, age_s=evil), dict(ACCT, headroom_pct=True, age_s=True),
            dict(ACCT, verdict=['low'], profile=['@x']), {}):
    text = ph(bad)
    assert len(text) < 200 and not any(ord(c) < 32 or 0x7f <= ord(c) <= 0x9f or c in '‮​' for c in text), repr(text)
print('ok')
PY
assert_rc "the map carries each agent's account; remote copies keep the usage and drop the profile name" 0
assert_eq "(scripted map account checks ran to their end)" "ok" "$OUT"

# Through the helper: a loop pass with a kit that answers puts the accounts on the map.
loop_world accountmap
mkdir -p "$WORK/ak"
run env PATH="$AC_BIN:$PATH" FAKE_AK_DIR="$WORK/ak" "$HELPER" autopilot --loop --once
assert_rc "a loop pass with a kit that has no ps yet exits 0" 0
assert_contains "(the kit was asked)" "$(cat "$WORK/ak/argv.log")" "ps --json"
assert_not_contains "and puts no account on the map" "$(cat "$(fleet_file)")" '"profile"'
cat >"$WORK/ak/ps.json" <<'JSON'
{"schema": "sessions-v1", "interface": 1, "generated_at": "2026-11-28T10:05:00Z", "sessions": [
 {"pid": 11, "mode": "interactive", "kind": "claude", "cli": "claude", "provider": null, "profile": "@work",
  "cwd": "/work", "started_at": "2026-11-28T10:00:00Z", "posture": "ask", "herdr_pane": "w1:p1",
  "capacity": {"verdict": "critical", "headroom_pct": 4, "resets_at": "2026-11-28T15:00:00Z", "age_s": 30}},
 {"pid": 12, "mode": "interactive", "kind": "codex", "cli": "codex", "provider": null, "profile": "@default",
  "cwd": "/work", "started_at": "2026-11-28T10:00:00Z", "posture": "auto", "herdr_pane": "w1:p2",
  "capacity": {"verdict": "ok", "headroom_pct": 61, "resets_at": null, "age_s": 900}}]}
JSON
: >"$FAKE_HERDR_DIR/argv.log"
run env PATH="$AC_BIN:$PATH" FAKE_AK_DIR="$WORK/ak" "$HELPER" autopilot --loop --passes 2 --interval 0
assert_rc "a loop with a kit that answers exits 0" 0
assert_eq "showing usage prompts and keys nobody" "0 0" "$(calls agent prompt) $(calls pane send-keys)"
assert_eq "the kit is asked ps and nothing else" "0" "$(grep -vc '^ps --json$' "$WORK/ak/argv.log")"
run env -u HERDR_ENV "$HELPER" fleet --json
assert_rc "fleet --json with accounts exits 0" 0
printf '%s\n' "$OUT" >"$WORK/fleet-accounts.json"
assert_contains "the map names the account of an agent here" "$OUT" '"profile": "@work"'
assert_contains "and its verdict" "$OUT" '"verdict": "critical"'
run python3 "$ROOT/tests/tools/validate_records.py" --doc "$ROOT/docs/schema/fleet-v1.json" "$WORK/fleet-accounts.json"
assert_rc "a map with accounts validates against fleet-v1" 0
run "$HELPER" fleet
assert_contains "fleet prints the account beside the agent" "$OUT" "[account @work critical 4% left resets 2026-11-28T15:00:00Z]"
assert_contains "and says when a reading is old" "$OUT" "[account @default 61% left old reading]"
# The other machine is handed the map of the pass before: a second run leaves it there.
run env PATH="$AC_BIN:$PATH" FAKE_AK_DIR="$WORK/ak" "$HELPER" autopilot --loop --once
run env HOME="$(box_home)" XDG_STATE_HOME="$(box_home)/.local/state" HERDR_ENV= "$HELPER" fleet --json
assert_rc "the copy on the other machine is a map" 0
printf '%s\n' "$OUT" >"$WORK/fleet-remote.json"
assert_contains "it keeps the verdict" "$OUT" '"verdict": "critical"'
assert_contains "and the share left" "$OUT" '"headroom_pct": 4'
assert_not_contains "and no profile name" "$OUT" '@work'
assert_not_contains "of any account" "$OUT" '@default'
run python3 "$ROOT/tests/tools/validate_records.py" --doc "$ROOT/docs/schema/fleet-v1.json" "$WORK/fleet-remote.json"
assert_rc "the remote copy validates against fleet-v1" 0
run env HOME="$(box_home)" XDG_STATE_HOME="$(box_home)/.local/state" HERDR_ENV= "$HELPER" fleet
assert_contains "fleet there prints the usage without a profile" "$OUT" "[account critical 4% left resets 2026-11-28T15:00:00Z]"
run "$HELPER" fleet ui --snapshot --filter all --group machine --width 120
assert_contains "fleet ui shows the account on the agent's row" "$OUT" "@work CRIT 4%"
run "$HELPER" fleet ui --snapshot --filter attention --group machine --width 120
assert_contains "and lists the agent whose fresh verdict is critical under Attention" "$OUT" "@work CRIT 4%"
export XDG_STATE_HOME=$LOOP_XDG_STATE
