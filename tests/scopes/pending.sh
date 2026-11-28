# shellcheck shell=bash
# Part of scope `autopilot` (sourced by autopilot.sh): pending plans. The
# machine report lists the plans of the repositories it knows that are not
# finished and that no lead record names — read only, bounded, nothing reached
# through a symlink that leaves the repository — and remembers the repositories
# it saw only when the daemon's own pass asks for it.

PD_SCRIPTS="$ROOT/skills/herdr-peers/scripts"

# --- the report finds pending plans ----------------------------------------------------------
new_world pending
run python3 - "$PD_SCRIPTS" "$WORK" <<'PY'
import hashlib, json, os, stat, subprocess, sys, tempfile, time
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import fleet_report as F

work = sys.argv[2]
tempfile.tempdir = work
NOW = time.time()
SERVER = 'a' * 64

def git_repo():
    r = os.path.realpath(tempfile.mkdtemp())
    subprocess.run(['git', 'init', '-q', r], check=True)
    os.makedirs(os.path.join(r, '.dwp', 'plans'))
    return r
def cid_of(doc):
    return hashlib.sha256(json.dumps(doc, sort_keys=True, separators=(',', ':')).encode()).hexdigest()
def plan(base, pid, status='in_progress', events=('approval', 'task_start'), age=0, tasks=None, blocked=None):
    """A plan as the plan tool writes it: state, contract, markdown and a
    journal whose approval cites the live contract id and the markdown digest."""
    d = os.path.join(base, '.dwp', 'plans', pid)
    os.makedirs(d)
    state = {'status': status, 'blocked': blocked, 'checkpoint': None,
             'tasks': tasks if tasks is not None else [
                 {'id': 'T-1', 'title': 'First', 'status': 'completed'},
                 {'id': 'T-2', 'title': 'Second', 'status': 'completed' if status == 'completed' else 'pending'}]}
    path = os.path.join(d, 'state.json')
    json.dump(state, open(path, 'w'))
    contract = {'plan': pid, 'title': 'Title of %s' % pid}
    json.dump(contract, open(os.path.join(d, 'contract.json'), 'w'))
    open(os.path.join(d, 'README.md'), 'w').write('# %s\n' % pid)
    cid, digest = cid_of(contract), hashlib.sha256(('# %s\n' % pid).encode()).hexdigest()
    with open(os.path.join(d, 'journal.ndjson'), 'w') as fh:
        for n, t in enumerate(events):
            ev = {'seq': n + 1, 'type': t}
            if t == 'approval':
                ev.update(contract_id=cid, plan_digest=digest)
            fh.write(json.dumps(ev) + '\n')
    if age:
        os.utime(path, (NOW - age, NOW - age))
    return d
def state_root():
    return tempfile.mkdtemp()
def lead(root, plan_id, repo_root=None, pane='local:w9:p9'):
    d = os.path.join(root, SERVER, 'leads')
    os.makedirs(d, exist_ok=True)
    doc = {'record': {'schema': 'herdr-peers/lead-v1', 'plan': plan_id, 'lead': pane, 'epoch': 1,
                      'succession': [], 'lanes': [], 'updated_at': '2026-11-28T10:00:00Z'}}
    if repo_root:
        doc['repo_root'] = repo_root
    json.dump(doc, open(os.path.join(d, '%s.json' % plan_id.replace('/', '_')), 'w'))
def report(root, panes, **kw):
    rep = F.report(panes, root=root, now=NOW, servers=[SERVER], **kw)
    assert F.valid_report(rep), rep
    return rep
def ids(rep):
    return [p['plan'] for p in rep['pending']]

# what is listed, and what is not
a = git_repo()
plan(a, 'PLAN_1_open')
plan(a, 'PLAN_2_done', status='completed')
plan(a, 'PLAN_3_led')
plan(a, 'PLAN_4_old', age=F.PENDING_WINDOW + 3600)
plan(a, 'PLAN_5_blocked', status='blocked', blocked={'reason': 'needs a token', 'needs': 'the developer', 'class': 'C2'})
plan(a, 'PLAN_6_new', status='pending', events=('approval',),
     tasks=[{'id': 'T-1', 'title': 'First', 'status': 'pending'}])
os.makedirs(os.path.join(a, '.dwp', 'plans', 'PLAN_7_nostate'))
d8 = plan(a, 'PLAN_8_garbage'); open(os.path.join(d8, 'state.json'), 'w').write('{not json')
outside = git_repo(); plan(outside, 'PLAN_9_linked')
os.symlink(os.path.join(outside, '.dwp', 'plans', 'PLAN_9_linked'), os.path.join(a, '.dwp', 'plans', 'PLAN_9_linked'))
os.makedirs(os.path.join(a, '.dwp', 'plans', 'not a plan id'))
open(os.path.join(a, '.dwp', 'plans', 'PLAN_file'), 'w').write('x')
root = state_root(); lead(root, 'PLAN_3_led', repo_root=a)
sub = os.path.join(a, 'src'); os.makedirs(sub)
rep = report(root, {'w1:p1': a, 'w1:p2': sub, 'w2:p1': outside})
mine = [p for p in rep['pending'] if p['repo_root'] == a]
assert sorted(p['plan'] for p in mine) == ['PLAN_1_open', 'PLAN_5_blocked', 'PLAN_6_new'], ids(rep)
assert [p['plan'] for p in rep['pending'] if p['repo_root'] == outside] == ['PLAN_9_linked'], \
    'a plan is listed where it really is, never through the link'
by = dict((p['plan'], p) for p in mine)
one = by['PLAN_1_open']
assert set(one) == set(F.PENDING_KEYS)
assert one['class'] == 'open' and one['tasks_done'] == 1 and one['tasks_total'] == 2, one
assert one['current_task'] == {'id': 'T-2', 'title': 'Second'}, one
assert one['approved'] is True and one['began'] is True and one['tracked'] is False, one
assert one['panes'] == ['w1:p1', 'w1:p2'], 'the panes whose directory is inside the working tree'
assert one['plan_dir'] == os.path.join(a, '.dwp', 'plans', 'PLAN_1_open')
assert one['detail']['title'] == 'Title of PLAN_1_open' and len(one['detail']['tasks']) == 2, one['detail']
assert F.TS_RE.fullmatch(one['state_updated_at']) and len(one['progress']) == 16
assert by['PLAN_5_blocked']['class'] == 'blocked' and by['PLAN_5_blocked']['blocker_class'] == 'C2'
assert by['PLAN_6_new']['began'] is False and by['PLAN_6_new']['approved'] is True, by['PLAN_6_new']
assert [p['plan'] for p in rep['plans']] == ['PLAN_3_led'], 'the led plan stays a led plan'
# the most recently changed first
os.utime(os.path.join(a, '.dwp', 'plans', 'PLAN_5_blocked', 'state.json'), (NOW - 7200, NOW - 7200))
os.utime(os.path.join(a, '.dwp', 'plans', 'PLAN_6_new', 'state.json'), (NOW - 3600, NOW - 3600))
order = [p['plan'] for p in report(root, {'w1:p1': a})['pending']]
assert order == ['PLAN_1_open', 'PLAN_6_new', 'PLAN_5_blocked'], order
# a plan just inside the 14 days is listed, one just outside is not
b = git_repo()
plan(b, 'PLAN_in', age=F.PENDING_WINDOW - 3600); plan(b, 'PLAN_out', age=F.PENDING_WINDOW + 60)
assert ids(report(state_root(), {'w1:p1': b})) == ['PLAN_in']
# a lead record with no repository names the plan anywhere; one of another repository does not
root2 = state_root(); lead(root2, 'PLAN_in')
assert ids(report(root2, {'w1:p1': b})) == []
root3 = state_root(); lead(root3, 'PLAN_in', repo_root=a)
assert ids(report(root3, {'w1:p1': b})) == ['PLAN_in'], 'a record of another repository is another plan'
root4 = state_root(); lead(root4, 'proj/PLAN_in', repo_root=b)
assert ids(report(root4, {'w1:p1': b})) == [], 'a qualified plan id names the same directory'
# approval: edited after it, amended after it, no journal
c = git_repo()
d = plan(c, 'PLAN_edit'); open(os.path.join(d, 'README.md'), 'a').write('edited\n')
plan(c, 'PLAN_amend', events=('approval', 'task_start', 'amendment'))
d = plan(c, 'PLAN_nojournal'); os.remove(os.path.join(d, 'journal.ndjson'))
by = dict((p['plan'], p) for p in report(state_root(), {'w1:p1': c})['pending'])
assert by['PLAN_edit']['approved'] is False and by['PLAN_amend']['approved'] is False
assert by['PLAN_nojournal']['approved'] is None and by['PLAN_nojournal']['began'] is True
# tracked by git: a plan that arrived with the repository
t = git_repo(); plan(t, 'PLAN_tracked'); plan(t, 'PLAN_local')
subprocess.run(['git', '-C', t, 'add', '-f', '.dwp/plans/PLAN_tracked/README.md'], check=True)
by = dict((p['plan'], p) for p in report(state_root(), {'w1:p1': t})['pending'])
assert by['PLAN_tracked']['tracked'] is True and by['PLAN_local']['tracked'] is False, by
assert F.tracked_plans(tempfile.mkdtemp()) is None, 'git cannot say outside a repository'
real = F.tracked_plans
F.tracked_plans = lambda base: None
try:
    assert all(p['tracked'] is True for p in report(state_root(), {'w1:p1': t})['pending']), \
        'when git cannot answer every plan counts as tracked'
finally:
    F.tracked_plans = real
# a directory that is not a git working tree top is not scanned
plain = os.path.realpath(tempfile.mkdtemp()); os.makedirs(os.path.join(plain, '.dwp', 'plans'))
plan(plain, 'PLAN_plain')
assert report(state_root(), {'w1:p1': plain})['pending'] == []
# confinement: a symlinked plans directory, a symlinked state file
e = git_repo(); os.rmdir(os.path.join(e, '.dwp', 'plans'))
os.symlink(os.path.join(outside, '.dwp', 'plans'), os.path.join(e, '.dwp', 'plans'))
assert report(state_root(), {'w1:p1': e})['pending'] == [], 'a symlinked plans directory'
e = git_repo(); os.makedirs(os.path.join(e, '.dwp', 'plans', 'PLAN_x'))
os.symlink(os.path.join(outside, '.dwp', 'plans', 'PLAN_9_linked', 'state.json'),
           os.path.join(e, '.dwp', 'plans', 'PLAN_x', 'state.json'))
assert report(state_root(), {'w1:p1': e})['pending'] == [], 'a symlinked state file'
# bounded: entries per repository, plans per report
big = git_repo()
for n in range(6):
    plan(big, 'PLAN_%02d' % n, age=n * 60)
keep = (F.MAX_PENDING, F.MAX_PENDING_ENTRIES)
try:
    F.MAX_PENDING = 3
    assert ids(report(state_root(), {'w1:p1': big})) == ['PLAN_00', 'PLAN_01', 'PLAN_02'], 'the most recent, capped'
    F.MAX_PENDING, F.MAX_PENDING_ENTRIES = keep[0], 2
    assert len(report(state_root(), {'w1:p1': big})['pending']) <= 2, 'at most that many entries are looked at'
finally:
    F.MAX_PENDING, F.MAX_PENDING_ENTRIES = keep
assert keep == (64, 256)
# one repository never fails the report
real = F.pending_in
def flaky(base, *rest):
    if base == big:
        raise RuntimeError('boom')
    return real(base, *rest)
F.pending_in = flaky
try:
    rep = report(state_root(), {'w1:p1': big, 'w1:p2': b})
finally:
    F.pending_in = real
assert rep['state'] == 'ok' and ids(rep) == ['PLAN_in'], rep['pending']
# with lead records that cannot be read, nothing is called unled
bad_root = state_root(); os.makedirs(os.path.join(bad_root, SERVER))
real = F.lead_records
def broken(*a, **k): raise OSError('no')
F.lead_records = broken
try:
    rep = F.report({'w1:p1': b}, root=bad_root, now=NOW, servers=[SERVER])
finally:
    F.lead_records = real
assert rep['state'] == 'unknown' and rep['pending'] == []

# --- known repositories ---------------------------------------------------------------------
k = git_repo(); plan(k, 'PLAN_k')
root = state_root(); path = os.path.join(root, F.KNOWN_REPOS_FILE)
assert ids(report(root, {'w1:p1': k})) == ['PLAN_k']
assert not os.path.exists(path), 'a report that was not asked to remember writes nothing'
assert report(root, {})['pending'] == [], 'and with its agents closed the repository is not known'
assert ids(report(root, {'w1:p1': k}, remember=True)) == ['PLAN_k']
info = os.lstat(path)
assert stat.S_ISREG(info.st_mode) and stat.S_IMODE(info.st_mode) == 0o600, oct(info.st_mode)
doc = json.load(open(path))
assert doc['schema'] == 'herdr-peers/known-repos-v1' and [r['path'] for r in doc['repos']] == [k], doc
rep = report(root, {})
assert ids(rep) == ['PLAN_k'] and rep['pending'][0]['panes'] == [], \
    'a repository whose agents closed is still known, and read without the flag'
before = os.stat(path).st_mtime_ns
report(root, {'w1:p1': k}, remember=True)
assert os.stat(path).st_mtime_ns == before, 'an unchanged list is not rewritten'
# 30 days
def write(doc, mode=0o600):
    if os.path.lexists(path):
        os.remove(path)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, mode)
    os.write(fd, (doc if isinstance(doc, str) else json.dumps(doc)).encode()); os.close(fd)
    os.chmod(path, mode)
entry = lambda p, age: {'path': p, 'seen_at': F.stamp_of(NOW - age)}
good = lambda *e: {'schema': 'herdr-peers/known-repos-v1', 'repos': list(e)}
write(good(entry(k, F.KNOWN_REPO_WINDOW - 3600)))
assert ids(report(root, {})) == ['PLAN_k']
write(good(entry(k, F.KNOWN_REPO_WINDOW + 3600)))
assert report(root, {})['pending'] == [], 'not seen for 30 days: forgotten'
report(root, {}, remember=True)
assert json.load(open(path))['repos'] == [], 'and dropped from the file'
# a file the report does not trust is ignored; the daemon's pass replaces it
for label, make in (
        ('readable by others', lambda: write(good(entry(k, 60)), 0o644)),
        ('malformed', lambda: write('{nope')),
        ('another schema', lambda: write({'schema': 'x', 'repos': [entry(k, 60)]})),
        ('an extra key', lambda: write(dict(good(entry(k, 60)), more=1))),
        ('a relative path', lambda: write(good({'path': 'rel/path', 'seen_at': F.stamp_of(NOW)}))),
        ('a bad stamp', lambda: write(good({'path': k, 'seen_at': 'yesterday'}))),
        ('a path twice', lambda: write(good(entry(k, 60), entry(k, 90)))),
        ('too many', lambda: write(good(*[entry('/r/%d' % n, 60) for n in range(F.MAX_KNOWN_REPOS + 1)]))),
        ('oversized', lambda: write(json.dumps(good(entry(k, 60))) + ' ' * (F.MAX_KNOWN_BYTES + 1)))):
    make()
    assert report(root, {})['pending'] == [], label
write(good(entry(k, 60)))
os.link(path, path + '.twin')
assert report(root, {})['pending'] == [], 'a second hard link'
os.remove(path + '.twin')
assert ids(report(root, {})) == ['PLAN_k']
os.remove(path)
target = os.path.join(root, 'elsewhere.json'); open(target, 'w').write(json.dumps(good(entry(k, 60))))
os.symlink(target, path)
assert report(root, {})['pending'] == [], 'a symlinked file is not read'
kept = open(target).read()
report(root, {'w1:p1': k}, remember=True)
assert not os.path.islink(path) and open(target).read() == kept, 'and never written through: it is replaced'
assert [r['path'] for r in json.load(open(path))['repos']] == [k]
# bounded: the 128 most recently seen
many = dict(('/r/%03d' % n, int(NOW) - n) for n in range(F.MAX_KNOWN_REPOS + 20))
assert F.store_known_repos(root, many)
got = F.read_known_repos(root, NOW)
assert len(got) == F.MAX_KNOWN_REPOS == 128 and '/r/000' in got and '/r/%03d' % (F.MAX_KNOWN_REPOS + 19) not in got
# a remembered path that is no longer a repository costs nothing
write(good(entry('/nonexistent/repo', 60), entry(k, 60)))
assert ids(report(root, {})) == ['PLAN_k']

# --- valid_report refuses a malformed pending list ------------------------------------------
rep = report(state_root(), {'w1:p1': k})
item = rep['pending'][0]
assert F.valid_report(dict(rep, pending=[])) and F.valid_report(dict((x, y) for x, y in rep.items() if x != 'pending'))
for label, bad in (
        ('not a list', {'x': 1}),
        ('a missing key', [dict((x, y) for x, y in item.items() if x != 'tracked')]),
        ('an extra key', [dict(item, more=1)]),
        ('a path-like id', [dict(item, plan='../x')]),
        ('a qualified id', [dict(item, plan='a/b')]),
        ('a relative repository', [dict(item, repo_root='rel')]),
        ('a plan directory elsewhere', [dict(item, plan_dir='/etc')]),
        ('a class it cannot have', [dict(item, **{'class': 'completed'})]),
        ('a progress that is no digest', [dict(item, progress='x')]),
        ('a stamp that is none', [dict(item, state_updated_at='now')]),
        ('approved as a word', [dict(item, approved='yes')]),
        ('began as null', [dict(item, began=None)]),
        ('tracked as a number', [dict(item, tracked=1)]),
        ('a pane that is none', [dict(item, panes=['x y'])]),
        ('too many panes', [dict(item, panes=['w1:p%d' % n for n in range(F.MAX_LIST + 1)])]),
        ('a hostile title', [dict(item, current_task={'id': 'T-1', 'title': 'a\x1b[2Jb'})]),
        ('a detail of another shape', [dict(item, detail={'title': 'x'})]),
        ('counts out of range', [dict(item, tasks_done=-1)]),
        ('the same plan twice', [item, dict(item)]),
        ('too many', [dict(item, plan='P%d' % n, plan_dir=os.path.join(k, '.dwp', 'plans', 'P%d' % n))
                      for n in range(F.MAX_PENDING + 1)])):
    assert not F.valid_report(dict(rep, pending=bad)), label
json.dump(rep, open(os.path.join(work, 'plans-pending.json'), 'w'))
print('ok')
PY
assert_rc "the report lists pending plans: bounded, confined, validated; known repositories kept only on the daemon's word" 0
assert_eq "(scripted pending checks ran to their end)" "ok" "$OUT"
run python3 "$ROOT/tests/tools/validate_records.py" --doc "$ROOT/docs/schema/plans-v1.json" "$WORK/plans-pending.json"
assert_rc "a report with a pending plan validates against plans-v1" 0
assert_eq "the report module still imports nothing from the helper" "0" \
  "$(grep -cE '^(import|from) +(herdr_peers|autopilot|brain|debate|fleet_ui)' "$PD_SCRIPTS/fleet_report.py")"

# `herdr-peers plans` and the report another machine's daemon runs stay read-only.
run "$HELPER" plans --json
assert_rc "plans --json exits 0" 0
assert_contains "and carries the pending list" "$OUT" '"pending"'
PD_PANES=$(printf '%s' '{"w1:p1": "/work"}' | base64 | tr -d '\n')
mkdir -p "$WORK/empty"
run sh -c 'cd "$1" && sed "s|^PANES_B64 = None|PANES_B64 = \"$2\"|" "$3" | python3 -' \
  sh "$WORK/empty" "$PD_PANES" "$PD_SCRIPTS/fleet_report.py"
assert_rc "the report runs as python3 - for another machine's daemon" 0
assert_contains "with its pending list" "$OUT" '"pending": []'
assert_eq "neither wrote the known-repositories file" "" \
  "$(find "$HOME" "$WORK/empty" -name 'known-repos.json*' 2>/dev/null)"

# --- the map carries pending plans; the copies left on other machines carry no detail -------------
run python3 - "$PD_SCRIPTS" "$WORK" <<'PY'
import json, os, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import autopilot, fleet_report as F
now = [1000.0]
class IO(object):
    self_machine = None
    def __init__(self): self.rows, self.report, self.sent, self.events, self.log, self.saved = [], None, [], [], [], None
    def sources(self): return ['local']
    def agents(self, m): return [dict(r) for r in self.rows]
    def read(self, m, p): return ''
    def state(self, m, p): return 'idle'
    def keys(self, *a): return True
    def prompt(self, m, p, t): self.sent.append((p, t)); return True
    def record(self, addr, kind, choice, outcome, dry, plan=None): self.log.append((outcome, choice.cls, plan))
    def warn(self, a, e): raise e
    def label(self, m): return m
    def identity(self): return {'pane': 'w9:p9', 'local_is': None, 'server': 'abc'}
    def plans(self, m, panes, f): return 'ok', self.report
    def save_fleet(self, t): self.saved = t
    def load_fleet(self): return None
    def event(self, e, dry): self.events.append((e['event'], e['plan']))
row = lambda pane, state='idle', **kw: dict({'pane': pane, 'state': state, 'agent': 'claude', 'seq': 1, 'turn': 1,
                                             'you': False, 'cwd': '/r'}, **kw)
DETAIL = {'title': 'Left behind', 'tasks': [{'id': 'T-1', 'title': 'First', 'status': 'completed'},
                                            {'id': 'T-2', 'title': 'Second', 'status': 'pending'}],
          'tasks_from': 0, 'blocker': None, 'summary': ['Goal: finish it'], 'summary_at': '2026-11-28T10:00:00Z'}
def pend(pid, **kw):
    return dict({'plan': pid, 'repo_root': '/r', 'plan_dir': '/r/.dwp/plans/%s' % pid, 'class': 'open',
                 'blocker_class': None, 'progress': '0123456789abcdef', 'state_updated_at': '2026-11-28T10:00:00Z',
                 'tasks_done': 1, 'tasks_total': 2, 'current_task': {'id': 'T-2', 'title': 'Second'},
                 'approved': True, 'began': True, 'tracked': False, 'panes': ['w1:p2', 'w1:p7'], 'detail': DETAIL}, **kw)
io = IO()
ap = autopilot.Autopilot(io, clock=lambda: now[0], sleep=lambda s: None, confirm=0, loop=True, grace=0)
io.rows = [row('w1:p2'), row('w1:p7', in_scope=False)]
io.report = {'plans': [], 'agents': [{'pane': 'w1:p2', 'cwd': '/r', 'repo_root': '/r', 'branch': None}],
             'queues': [], 'pending': [pend('PLAN_5_left')]}
ap.run_pass()
m = json.loads(io.saved)
assert F.valid_fleet(m), m
got = m['machines'][0]['pending']
assert len(got) == 1 and got[0]['plan'] == 'PLAN_5_left' and got[0]['repo_root'] == '/r', got
assert got[0]['tasks_done'] == 1 and got[0]['tasks_total'] == 2 and got[0]['current_task']['title'] == 'Second'
assert got[0]['approved'] is True and got[0]['began'] is True and got[0]['tracked'] is False
assert got[0]['panes'] == ['w1:p2'], 'only the agents on the map are named: never one out of scope'
assert got[0]['detail'] == DETAIL and 'plan_dir' not in got[0], got[0]
assert io.sent == [] and io.events == [], 'showing a pending plan prompts nobody and tells nobody'
assert not any('adopt' in (c or '') for _, c, _ in io.log), io.log
far = autopilot.remote_copy(m)
there = far['machines'][0]['pending'][0]
assert there['detail'] is None and there['progress'] == '0123456789abcdef' and there['panes'] == ['w1:p2'], there
assert 'Left behind' not in json.dumps(far) and 'Goal: finish it' not in json.dumps(far), 'no plan content leaves'
assert F.valid_fleet(far)
json.dump(m, open(os.path.join(sys.argv[2], 'fleet-pending.json'), 'w'))
json.dump(far, open(os.path.join(sys.argv[2], 'fleet-pending-remote.json'), 'w'))
# a map without pending plans is the map it always was
io.report = dict(io.report, pending=[])
now[0] += 400; ap.run_pass()
assert 'pending' not in json.loads(io.saved)['machines'][0]
io.report = dict((k, v) for k, v in io.report.items() if k != 'pending')
now[0] += 400; ap.run_pass()
assert 'pending' not in json.loads(io.saved)['machines'][0], 'a report of an older helper'
# valid_fleet refuses a malformed pending list
good = m['machines'][0]['pending'][0]
for label, bad in (('not a list', {'a': 1}), ('an entry that is no object', ['x']), ('no plan id', [dict(good, plan=None)]),
                   ('a class that is no string', [dict(good, **{'class': 5})]),
                   ('approved as a word', [dict(good, approved='yes')]), ('began as a number', [dict(good, began=1)]),
                   ('tracked as a word', [dict(good, tracked='no')]), ('panes that are no strings', [dict(good, panes=[1])]),
                   ('counts as words', [dict(good, tasks_done='1')]), ('a current task of another shape', [dict(good, current_task='T-2')]),
                   ('a detail of another shape', [dict(good, detail={'title': 5})]),
                   ('too many', [dict(good, plan='P%d' % n) for n in range(F.MAX_PENDING + 1)])):
    doc = json.loads(json.dumps(m)); doc['machines'][0]['pending'] = bad
    assert not F.valid_fleet(doc), label
print('ok')
PY
assert_rc "pending plans are on the map with their progress and the agents of their checkout; remote copies carry no detail" 0
assert_eq "(scripted pending map checks ran to their end)" "ok" "$OUT"
run python3 "$ROOT/tests/tools/validate_records.py" --doc "$ROOT/docs/schema/fleet-v1.json" "$WORK/fleet-pending.json"
assert_rc "a map with a pending plan validates against fleet-v1" 0
run python3 "$ROOT/tests/tools/validate_records.py" --doc "$ROOT/docs/schema/fleet-v1.json" "$WORK/fleet-pending-remote.json"
assert_rc "and so does the copy left on other machines" 0

# `herdr-peers fleet` prints them.
PD_XDG_STATE=$XDG_STATE_HOME
export XDG_STATE_HOME="$WORLD/xdg-state"
mkdir -p "$XDG_STATE_HOME/herdr-peers"
cp "$WORK/fleet-pending.json" "$XDG_STATE_HOME/herdr-peers/fleet.json"
run "$HELPER" fleet
assert_rc "fleet with a pending plan exits 0" 0
assert_contains "fleet prints the pending plan" "$OUT" "pending PLAN_5_left"
assert_contains "marked as having no lead record" "$OUT" "no lead record"
assert_contains "with its progress" "$OUT" "1/2 tasks"
assert_contains "its current task" "$OUT" "now: Second"
assert_contains "and the agents of its checkout" "$OUT" "agents: w1:p2"
run "$HELPER" fleet ui --snapshot --filter all --width 120
assert_rc "fleet ui --snapshot with a pending plan exits 0" 0
assert_contains "the watcher shows it as pending" "$OUT" "PENDING"
assert_contains "and says it has no lead record" "$OUT" "no lead record"
export XDG_STATE_HOME="$PD_XDG_STATE"
