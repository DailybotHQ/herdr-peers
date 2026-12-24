# shellcheck shell=bash
# Scope `templates`: the templates exist, the delegation-record schema
# carries the plan-agnostic delegation fields, every record the helper writes
# in every state validates against it, and the message templates match what
# the helper actually sends.

TPL="$ROOT/skills/herdr-peers/templates"
SCHEMA="$TPL/delegation-record.json"
VALIDATE="$ROOT/tests/tools/validate_records.py"

for f in grant.md ask.md media-ask.md reply.md notice.md delegation-record.json; do
  check "template $f exists" test -s "$TPL/$f"
done
for f in HUMAN_NOTE.md DEBATE_BRIEF.md RESEARCH_BRIEF.md ROUND_BRIEF.md ROUND_SYNTHESIS.md \
  LEAD_CHECKS.md ballots.json claims.json DECISION.md STATE_OF_THE_ART.md STRESS_TEST.md \
  REPLICATION.md FIXLOG.md TEAM_BRIEF.md STRESS_TEST_BRIEF.md HANDOFF.md; do
  check "debate template $f exists" test -s "$TPL/debate/$f"
done
assert_contains "the stress-test brief forbids external actions" "$(cat "$TPL/debate/STRESS_TEST_BRIEF.md")" "No external actions"
assert_contains "the stress-test brief asks for a claims ledger with seeded keys" "$(cat "$TPL/debate/STRESS_TEST_BRIEF.md")" "with exactly
these keys"
assert_contains "the stress-test brief counts the forced verdict as a ballot" "$(cat "$TPL/debate/STRESS_TEST_BRIEF.md")" ".ballot.json"
assert_contains "the handoff packet carries each lane's last capacity" "$(cat "$TPL/debate/HANDOFF.md")" "Lanes and their last capacity"
assert_eq "the round synthesis positions table has as many separator cells as header cells" "6 6" \
  "$(grep -A1 '^| Pane | Provider | Capacity' "$TPL/debate/ROUND_SYNTHESIS.md" | awk -F'|' '{print NF - 2}' | tr '\n' ' ' | sed 's/ $//')"
assert_contains "the debate brief forbids external actions" "$(cat "$TPL/debate/DEBATE_BRIEF.md")" "No external actions"
assert_contains "the debate brief fixes a one-line reply" "$(cat "$TPL/debate/DEBATE_BRIEF.md")" "reply with exactly one line"
assert_contains "the research brief forbids external actions" "$(cat "$TPL/debate/RESEARCH_BRIEF.md")" "No external actions"
assert_contains "the research brief asks for a claims ledger" "$(cat "$TPL/debate/RESEARCH_BRIEF.md")" "herdr-peers/claims-v1"

fields=$(python3 -c 'import json,sys; s=json.load(open(sys.argv[1])); print(" ".join(sorted(s["required"])))' "$SCHEMA")
for k in server_id task transport via kind profile target worktree prompt_digest state result_path; do
  assert_contains "schema requires delegation field $k" " $fields " " $k "
done
states=$(python3 -c 'import json,sys; s=json.load(open(sys.argv[1])); print(",".join(s["properties"]["state"]["enum"]))' "$SCHEMA")
assert_eq "state enum covers asks, notices, lead records and autopilot" \
  "launched,completed,failed,cancelled,unroutable,sent,received,claimed,refreshed,handed_over,taken_over,released,adopted,stepped_down,rejected,appointed,verified,keyed,nudged,left,gave_up" "$states"
roles=$(python3 -c 'import json,sys; s=json.load(open(sys.argv[1])); print(",".join(s["properties"]["role"]["enum"]))' "$SCHEMA")
assert_eq "role enum covers asks, notices, lead records and autopilot" "caller,delegate,notifier,notified,lead,autopilot" "$roles"

# The media ask: its rules, and one reply contract in the template and the guide.
media_ask=$(cat "$TPL/media-ask.md")
for rule in "First run \`herdr-peers check --pane" "Do not overwrite an existing file" "delegate this to another agent" "Never make a substitute with code" \
  "No download links, task ids or voice ids"; do
  assert_contains "the media ask says: $rule" "$media_ask" "$rule"
done
run python3 - "$TPL/media-ask.md" "$TPL/../media.md" <<'PY'
import json, sys
def reply(path):
    lines = [l for l in open(path, encoding='utf-8') if l.startswith('{"status"')]
    assert len(lines) == 1, (path, len(lines))
    return json.loads(lines[0])
ask, guide = reply(sys.argv[1]), reply(sys.argv[2])
assert list(ask) == list(guide) == ['status', 'files', 'notes'], (list(ask), list(guide))
assert list(ask['files'][0]) == list(guide['files'][0]) == ['path', 'format', 'bytes', 'sha256']
assert isinstance(ask['notes'], list) and isinstance(guide['notes'], list)
text = open(sys.argv[2], encoding='utf-8').read()
for status in ask['status'].split('|'):
    assert '| `%s` |' % status in text, status
assert guide['status'] in ask['status'].split('|')
PY
assert_rc "media.md and the media ask share one reply contract" 0
new_world media
awk '/^```/ { n++; next } n == 1' "$TPL/media-ask.md" >"$WORK/media-ask.txt"
run "$HELPER" ask local:w1:p2 - <"$WORK/media-ask.txt"
assert_rc "the media ask passes the helper's hygiene on stdin" 0
last_prompt local w1:p2 >"$WORK/media-sent.txt"
assert_contains "the peer receives the reply contract intact" "$(cat "$WORK/media-sent.txt")" '{"status": "complete|partial|blocked|failed"'
run as_pane w1:p2 "$HELPER" check "$WORK/media-sent.txt"
assert_rc "the peer's check says it may answer the media ask" 0

# Drive the helper through every record-writing path in one world.
new_world records
id=$("$HELPER" ask --task T-demo --profile work --worktree /wt/a local:w1:p2 "Template run")   # caller launched
last_prompt local w1:p2 >"$WORK/ask.txt"
as_pane w1:p2 "$HELPER" check "$WORK/ask.txt" >/dev/null                                      # delegate launched
as_pane w1:p2 "$HELPER" reply local:w1:p1 "$id" "done" >/dev/null                              # delegate completed
last_prompt local w1:p1 >"$WORK/reply.txt"
"$HELPER" check "$WORK/reply.txt" >/dev/null                                                   # caller completed (message)
id2=$("$HELPER" ask local:w1:p2 "second")
last_prompt local w1:p2 >"$WORK/ask2.txt"
as_pane w1:p2 "$HELPER" check "$WORK/ask2.txt" >/dev/null                                     # delegate launched
as_pane w1:p2 "$HELPER" reply local:w1:p1 "$id2" "two" >/dev/null
"$HELPER" wait "$id2" --timeout 2 >/dev/null 2>&1                                              # caller completed (pane-capture)
id3=$("$HELPER" ask --fanout 5 --reason "demo" local:w1:p2 "third")
"$HELPER" cancel "$id3" --reason "not needed" >/dev/null                                       # caller cancelled
FAKE_HERDR_FAIL="agent prompt" "$HELPER" ask local:w1:p2 "will fail" >/dev/null 2>&1          # caller failed
id4=$("$HELPER" ask local:w1:p2 "unroutable")
last_prompt local w1:p2 >"$WORK/ask4.txt"
as_pane w1:p2 "$HELPER" check "$WORK/ask4.txt" >/dev/null
FAKE_HERDR_FAIL="agent prompt" as_pane w1:p2 "$HELPER" reply local:w1:p1 "$id4" "lost" >/dev/null 2>&1
"$HELPER" notify local:w1:p2 "a notice" >/dev/null                                            # notifier sent
last_prompt local w1:p2 >"$WORK/notice.txt"
as_pane w1:p2 "$HELPER" check "$WORK/notice.txt" >/dev/null 2>&1                              # notified received
FAKE_HERDR_FAIL="agent prompt" "$HELPER" notify local:w1:p2 "lost notice" >/dev/null 2>&1     # notifier failed
LOG="$(state_log)"
seen=$(python3 -c 'import json,sys; print(" ".join(sorted({(json.loads(l)["role"]+":"+json.loads(l)["state"]) for l in open(sys.argv[1]) if l.strip()})))' "$LOG")
assert_eq "the run covers every role and state the helper writes" \
  "caller:cancelled caller:completed caller:failed caller:launched caller:unroutable delegate:completed delegate:launched delegate:unroutable notified:received notifier:failed notifier:sent" "$seen"
run python3 "$VALIDATE" "$SCHEMA" "$LOG"
assert_rc "every helper log line validates against delegation-record.json" 0
assert_contains "the validator saw all lines" "$OUT" "valid 20"
assert_contains "task, profile and worktree are recorded" "$(head -1 "$LOG")" '"worktree": "/wt/a"'

# The validator is not vacuous.
head -1 "$LOG" | sed 's/"launched"/"running"/' >"$WORK/bad-state.ndjson"
run python3 "$VALIDATE" "$SCHEMA" "$WORK/bad-state.ndjson"
assert_rc "an unknown state is rejected" 1
head -1 "$LOG" | sed 's/^{/{"prompt": "leaked text", /' >"$WORK/extra.ndjson"
run python3 "$VALIDATE" "$SCHEMA" "$WORK/extra.ndjson"
assert_rc "an extra field (e.g. prompt text) is rejected" 1
head -1 "$LOG" | python3 -c 'import json,sys; d=json.loads(sys.stdin.read()); d.pop("via"); print(json.dumps(d))' >"$WORK/missing.ndjson"
run python3 "$VALIDATE" "$SCHEMA" "$WORK/missing.ndjson"
assert_rc "a missing delegation field is rejected" 1

# The DWP_PLAN mirror carries the same shape.
mkdir -p "$WORK/plan"
DWP_PLAN="$WORK/plan" "$HELPER" ask local:w1:p2 "mirrored" >/dev/null
run python3 "$VALIDATE" "$SCHEMA" "$WORK/plan/analysis_results/delegations.ndjson"
assert_rc "mirrored plan records validate too" 0

# Message templates match the helper's real output.
grant=$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import herdr_peers as h; print(h.GRANT_LINE)' "$ROOT/skills/herdr-peers/scripts")
clause=$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import herdr_peers as h; print(h.REPLY_CLAUSE)' "$ROOT/skills/herdr-peers/scripts")
for f in grant.md ask.md; do
  assert_contains "$f carries the grant line verbatim" "$(cat "$TPL/$f")" "$grant"
  assert_contains "$f carries the ask stamp shape" "$(cat "$TPL/$f")" \
    "[herdr-peers] protocol=1 from=<machine_id>:<pane_id> reply=yes depth=0 id=<ulid>"
done
assert_contains "reply.md carries the reply clause verbatim" "$(cat "$TPL/reply.md")" "$clause"
nclause=$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import herdr_peers as h; print(h.NOTICE_CLAUSE)' "$ROOT/skills/herdr-peers/scripts")
assert_contains "notice.md carries the notice clause verbatim" "$(cat "$TPL/notice.md")" "$nclause"
assert_contains "notice.md carries the notice stamp shape" "$(cat "$TPL/notice.md")" \
  "[herdr-peers] protocol=1 from=<machine_id>:<pane_id> reply=no depth=0 id=<ulid>"
nreal=$(sed -n '/^\[herdr-peers\]/p' "$WORK/notice.txt" | sed -E 's/from=[^ ]+/from=<machine_id>:<pane_id>/; s/id=[0-9A-Z]{26}$/id=<ulid>/')
assert_eq "a real notice stamp reduces to the template shape" \
  "[herdr-peers] protocol=1 from=<machine_id>:<pane_id> reply=no depth=0 id=<ulid>" "$nreal"
assert_contains "reply.md carries the reply stamp shape" "$(cat "$TPL/reply.md")" \
  "[herdr-peers] protocol=1 reply-to=<ulid> from=<machine_id>:<pane_id> depth=1"
real=$(sed -n '/^\[herdr-peers\]/p' "$WORK/ask.txt" | sed -E 's/from=[^ ]+/from=<machine_id>:<pane_id>/; s/id=[0-9A-Z]{26}$/id=<ulid>/')
assert_eq "a real ask stamp reduces to the template shape" \
  "[herdr-peers] protocol=1 from=<machine_id>:<pane_id> reply=yes depth=0 id=<ulid>" "$real"
