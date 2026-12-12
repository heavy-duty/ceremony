#!/usr/bin/env bash
# shellcheck disable=SC2016 # the bash -c programs expand in the child, not here
# No duplicate test CI after a merge (#645 B). lib/tested-tree.sh decides;
# actions/tested-tree/run.sh gathers the facts. Every doubt runs CI. set -u,
# not -e: failures are behaviour for the harness to read.
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=test/harness.sh
. "$ROOT/test/harness.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# ---- the decision ---------------------------------------------------------------
# shellcheck source=lib/tested-tree.sh
. "$ROOT/lib/tested-tree.sh"
TREE=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
SCAN_ONE=$'opt-in\ntied test'
SCAN_TWO=$'opt-in\ntied test\ntied lint'
art() { # job [run] [field=value...] → one candidate line
  local job="$1" run="${2:-901}" head=hd event=pull_request conclusion=success path=.github/workflows/ci.yml expired=false name kv
  name="ceremony-tested-tree-$TREE-$job"
  shift 2 2>/dev/null || shift $#
  for kv in "$@"; do printf -v "${kv%%=*}" '%s' "${kv#*=}"; done
  printf '%s %s %s %s %s %s %s\n' "$name" "$run" "$head" "$event" "$conclusion" "$path" "$expired"
}
GOOD="$(art test)"
decide() { # KEY=VALUE... over a push whose merged PR passed this workflow on its tree
  env EVENT=push CATEGORY="# category: test" SCAN="$SCAN_ONE" PUSH_TREE="$TREE" MERGED_HEAD=hd \
    OWN_PATH=.github/workflows/ci.yml CANDIDATES="$GOOD" "$@" bash "$ROOT/lib/tested-tree.sh"
}
check "a merge whose tree every tied job of the PR's run recorded is a duplicate" 0 "duplicate=true" decide
check "...a guard workflow's too" 0 "duplicate=true" decide CATEGORY="# category: guard"
check "a release workflow is never skipped" 0 "duplicate=false" decide CATEGORY="# category: release"
check "...nor build" 0 "duplicate=false" decide CATEGORY="# category: build"
check "...nor deploy" 0 "duplicate=false" decide CATEGORY="# category: deploy"
check "...nor a workflow with no category line" 0 "duplicate=false" decide CATEGORY="name: CI"
check "a workflow that has not opted in never skips" 0 "has not opted in" decide SCAN=$'tied test'
check "an opted-in workflow with no tied job never skips" 0 "no job is tied" decide SCAN=opt-in
check "a tied job that reads the event refuses the skip" 0 "may run differently on a push: test reads github.event_name" \
  decide SCAN=$'opt-in\ntied test\ntaint test reads github.event_name'
check "a pull_request run is never a duplicate" 0 "duplicate=false" decide EVENT=pull_request
check "a schedule run is never a duplicate" 0 "duplicate=false" decide EVENT=schedule
check "a push no merged PR explains runs CI" 0 "duplicate=false" decide MERGED_HEAD=
check "an unread tree runs CI" 0 "duplicate=false" decide PUSH_TREE=
check "an unread workflow path runs CI" 0 "duplicate=false" decide OWN_PATH=
check "no record for this tree runs CI" 0 "duplicate=false" decide CANDIDATES=
check "a record of an older base (another tree) does not count, whatever the API filter returned" 0 "duplicate=false" \
  decide CANDIDATES="$(art test 901 | sed "s/$TREE/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/")"
check "another job's record does not count for this one" 0 "duplicate=false" decide CANDIDATES="$(art lint)"
check "another PR's run on the same tree does not count" 0 "duplicate=false" decide CANDIDATES="$(art test 901 head=hx)"
check "a failed run does not count" 0 "duplicate=false" decide CANDIDATES="$(art test 901 conclusion=failure)"
check "a cancelled run does not count" 0 "duplicate=false" decide CANDIDATES="$(art test 901 conclusion=cancelled)"
check "another workflow's run does not count" 0 "duplicate=false" decide CANDIDATES="$(art test 901 path=.github/workflows/e2e.yml)"
check "a push run does not count" 0 "duplicate=false" decide CANDIDATES="$(art test 901 event=push)"
check "an expired record does not count" 0 "duplicate=false" decide CANDIDATES="$(art test 901 expired=true)"
check "one good candidate among others is enough" 0 "duplicate=true" \
  decide CANDIDATES="$(art test 902 conclusion=failure)
$GOOD"
check "two tied jobs: both recorded by one run skips" 0 "duplicate=true" decide SCAN="$SCAN_TWO" CANDIDATES="$(art test 901)
$(art lint 901)"
check "...one tied job that recorded nothing (a head checkout) runs CI" 0 "first missing: lint" \
  decide SCAN="$SCAN_TWO" CANDIDATES="$GOOD"
check "...records from two different runs do not add up" 0 "duplicate=false" decide SCAN="$SCAN_TWO" CANDIDATES="$(art test 901)
$(art lint 902)"

# ---- the scan: opt-in, tied jobs, and steps that can differ on a push ---------
scan() { tested_tree_scan <<<"$1"; }
WF_HEAD=$'# category: test\n# tested-tree: merge-ref\nname: CI\non: [pull_request, push]\njobs:\n  tested-tree:\n    steps:\n      - uses: x\n'
tied_job() { # job, extra lines → a tied job block
  printf '  %s:\n    needs: tested-tree\n    if: ${{ !cancelled() && needs.tested-tree.outputs.duplicate != '"'"'true'"'"' }}\n    steps:\n      - uses: actions/checkout@v4\n%s' "$1" "${2:-}"
}
check "the opt-in line and the tied jobs are read" 0 $'opt-in\ntied test' scan "$WF_HEAD$(tied_job test)"
check "a job that is not tied is not listed" 0 "opt-in" scan "$WF_HEAD$(printf '  lint:\n    steps: []\n')"
check "the opt-in line must be its own line" 0 "" scan $'# category: test\n# tested-tree: merge-ref please\njobs:\n'
for case in \
  "the event name or the whole context|      - if: github.event_name == 'push'\n        run: deploy" \
  "a git ref of the event|      - if: github.ref == 'refs/heads/main'\n        run: upload" \
  "a git ref of the event|      - if: github.ref_name == 'main'\n        run: upload" \
  "a git ref of the event|      - if: github.ref_protected\n        run: long" \
  "a secret|      - if: secrets.TOKEN != ''\n        run: e2e" \
  "a secret|      - if: env.HAS_SECRET == 'true'\n        run: e2e" \
  "the event payload|      - run: echo \${{ github.event.after }}" \
  "the event name or the whole context|      - run: echo \${{ github['event_name'] }}" \
  "the event name or the whole context|      - run: echo \${{ toJSON(github.event) }}" \
  "the event from the environment|      - run: if [ \"\$GITHUB_EVENT_NAME\" = push ]; then make full; fi" \
  "the event from the environment|      - run: test \"\${GITHUB_REF}\" = refs/heads/main \&\& make slow" \
  "the event from the environment|      - run: jq .pull_request \"\$GITHUB_EVENT_PATH\"" \
  "a configuration variable|      - run: make test FLAGS=\${{ vars.TEST_FLAGS }}" ; do
  why="${case%%|*}" body="${case#*|}"
  check "a tied job that reads $why refuses the skip ($(printf '%b' "$body" | tail -n 1 | sed 's/^ *//' | cut -c1-40))" 0 "taint test reads $why" \
    scan "$WF_HEAD$(tied_job test "$(printf '%b' "$body")")"
done
check "a tied matrix job refuses the skip: its legs would cover each other" 0 "taint test is a matrix job" \
  scan "$WF_HEAD$(tied_job test "$(printf '%s\n' '    strategy:' '      matrix:' '        os: [a, b]')")"
check "a tied job in an environment refuses the skip" 0 "taint test runs in an environment" \
  scan "$WF_HEAD$(tied_job test "$(printf '%s\n' "    environment: ci")")"
check "a tied job that uses a local action refuses the skip" 0 "taint test uses a local action" \
  scan "$WF_HEAD$(tied_job test "$(printf '%s\n' '      - uses: ./.github/actions/test-suite')")"
check "...but the local record step is not one" 0 $'opt-in\ntied test' \
  scan "$WF_HEAD$(tied_job test "$(printf '%s\n' '      - uses: ./actions/tested-tree' '        with:' '          record: "true"')")"
check "workflow-level env that reads the event refuses the skip" 0 "taint workflow reads the event name or the whole context" \
  scan "$(printf '%s\n' '# category: test' '# tested-tree: merge-ref' 'env:' '  MODE: ${{ github.event_name }}' 'jobs:')
$(tied_job test)"
check "...or a secret" 0 "taint workflow reads a secret" \
  scan "$(printf '%s\n' '# category: test' '# tested-tree: merge-ref' 'env:' '  TOKEN: ${{ secrets.NPM }}' 'jobs:')
$(tied_job test)"
check "a workflow-level concurrency group may read the event: it changes nothing that runs" 0 $'opt-in\ntied test' \
  scan "$(printf '%s\n' '# category: test' '# tested-tree: merge-ref' 'concurrency:' '  group: ci-${{ github.event_name }}' 'jobs:')
$(tied_job test)"
check "a job that needs a tied job skips with it, so it is tied too" 0 $'tied test\ntied e2e' \
  scan "$WF_HEAD$(tied_job test)
$(printf '%s\n' '  e2e:' '    needs: test' '    steps:' '      - run: make e2e')"
check "...transitively, through a list" 0 $'tied test\ntied e2e\ntied report' \
  scan "$WF_HEAD$(tied_job test)
$(printf '%s\n' '  e2e:' '    needs: [lint, test]' '  report:' '    needs:' '      - e2e')"
check "...and its own event reads taint the workflow" 0 "taint e2e reads the event name" \
  scan "$WF_HEAD$(tied_job test)
$(printf '%s\n' '  e2e:' '    needs: test' "    if: github.event_name == 'push'")"
check "a job gated on needs['tested-tree'] is tied" 0 "tied test" \
  scan "$(printf '%s\n' '# tested-tree: merge-ref' 'jobs:' '  test:' "    if: needs['tested-tree'].outputs.duplicate != 'true'")"
check "jobs at a four-space indent are read" 0 "tied test" \
  scan "$(printf '%s\n' '# tested-tree: merge-ref' 'jobs:' '    test:' "        if: needs.tested-tree.outputs.duplicate != 'true'" '        steps:' '          - run: echo ${{ github.event_name }}')"
check "...and their taint too" 0 "taint test reads the event name" \
  scan "$(printf '%s\n' '# tested-tree: merge-ref' 'jobs:' '    test:' "        if: needs.tested-tree.outputs.duplicate != 'true'" '        steps:' '          - run: echo ${{ github.event_name }}')"
check "a quoted job key is read" 0 "tied test" \
  scan "$(printf '%s\n' '# tested-tree: merge-ref' 'jobs:' '  "test":' "    if: needs.tested-tree.outputs.duplicate != 'true'")"
check "a tied job that calls a reusable workflow refuses the skip" 0 "taint test calls a reusable workflow" \
  scan "$WF_HEAD$(printf '%s\n' '  test:' '    needs: tested-tree' "    if: \${{ !cancelled() && needs.tested-tree.outputs.duplicate != 'true' }}" '    uses: ./.github/workflows/e2e.yml')"
check "the draft flag is the one event field a tied job may read" 0 $'opt-in\ntied test' \
  scan "$WF_HEAD$(tied_job test | sed 's/!cancelled() \&\& /!cancelled() \&\& github.event.pull_request.draft != true \&\& /')"
check "an untied job may read the event: it is never skipped" 0 $'opt-in\ntied test' \
  scan "$WF_HEAD$(printf '%s\n' '  release-exercise:' "    if: github.event_name == 'pull_request'")
$(tied_job test)"
check "a comment naming the event taints nothing" 0 $'opt-in\ntied test' \
  scan "$WF_HEAD$(tied_job test '      # not on github.event_name')"

# ---- the action: answering (a push) --------------------------------------------
# The stub serves JSON and applies the --jq filter the script passes, with the
# script's environment, so the filters themselves are under test.
mkdir -p "$TMP/stub"
cat >"$TMP/stub/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$GH_RECORD"
[ -n "${GH_FAIL_ALL:-}" ] && exit 1
filter=""
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
  [ "${args[$i]}" = --jq ] && filter="${args[$((i + 1))]}"
done
case "$*" in
  *"git/commits/"*) json="{\"tree\":{\"sha\":\"${GH_TREE}\"}}" ;;
  *"contents/.github/workflows/ci.yml"*) printf '%b' "$GH_WORKFLOW"; exit 0 ;;
  *"/commits/"*"/pulls"*) json="$GH_PULLS" ;;
  *"actions/artifacts"*"name=ceremony-tested-tree-"*"-lint"*) json="${GH_ARTIFACTS_LINT:-{\"artifacts\":[]\}}" ;;
  *"actions/artifacts"*) json="$GH_ARTIFACTS" ;;
  *"actions/runs/901"*) json="$GH_RUN" ;;
  *) echo "unexpected gh call: $*" >&2; exit 1 ;;
esac
if [ -n "$filter" ]; then jq -r "$filter" <<<"$json"; else printf '%s\n' "$json"; fi
STUB
chmod +x "$TMP/stub/gh"
PULLS_OK='[{"merged_at":"2026-12-10T10:00:00Z","merge_commit_sha":"m1","head":{"sha":"hd"}}]'
arts() { # tree job → the artifacts listing for one record
  printf '{"artifacts":[{"name":"ceremony-tested-tree-%s-%s","expired":false,"workflow_run":{"id":901,"head_sha":"hd"}}]}' "$1" "$2"
}
OPTED='# category: test\n# tested-tree: merge-ref\nname: CI\njobs:\n  test:\n    needs: tested-tree\n    if: ${{ !cancelled() \&\& needs.tested-tree.outputs.duplicate != '"'"'true'"'"' }}\n    steps:\n      - run: make\n'
tree() { # $1 = event; rest = env → the action's stdout, then its outputs
  local event="$1"
  shift
  : >"$TMP/record"
  : >"$TMP/out"
  env PATH="$TMP/stub:$PATH" GH_RECORD="$TMP/record" GITHUB_REPOSITORY=o/r \
    GITHUB_EVENT_NAME="$event" GITHUB_SHA=m1 GITHUB_OUTPUT="$TMP/out" RUNNER_TEMP="$TMP" GITHUB_JOB=test \
    GITHUB_WORKFLOW_REF="o/r/.github/workflows/ci.yml@refs/heads/main" \
    GH_TREE="$TREE" GH_WORKFLOW="$OPTED" GH_PULLS="$PULLS_OK" \
    GH_ARTIFACTS="$(arts "$TREE" test)" GH_RUN='{"event":"pull_request","conclusion":"success","path":".github/workflows/ci.yml"}' \
    "$@" bash "$ROOT/actions/tested-tree/run.sh" && cat "$TMP/out"
}
check "a merge every tied job of the PR's own run recorded skips" 0 "duplicate=true" tree push
check "...read at the pushed commit's workflow text" 0 "contents/.github/workflows/ci.yml?ref=m1" cat "$TMP/record"
check "...asking for each tied job's record by name" 0 "name=ceremony-tested-tree-$TREE-test" cat "$TMP/record"
check "a workflow that has not opted in runs" 0 "has not opted in" tree push GH_WORKFLOW="${OPTED/'# tested-tree: merge-ref\n'/}"
check "a release workflow runs" 0 "duplicate=false" tree push GH_WORKFLOW="${OPTED/'# category: test'/'# category: release'}"
check "a tied job with a push-only step runs" 0 "duplicate=false" \
  tree push GH_WORKFLOW="$OPTED"'      - if: github.event_name == '"'"'push'"'"'\n        run: upload\n'
check "a second tied job with no record runs" 0 "first missing: lint" \
  tree push GH_WORKFLOW="$OPTED"'  lint:\n    needs: tested-tree\n    if: ${{ !cancelled() \&\& needs.tested-tree.outputs.duplicate != '"'"'true'"'"' }}\n'
check "...and skips once it recorded in the same run" 0 "duplicate=true" \
  tree push GH_WORKFLOW="$OPTED"'  lint:\n    needs: tested-tree\n    if: ${{ !cancelled() \&\& needs.tested-tree.outputs.duplicate != '"'"'true'"'"' }}\n' \
  GH_ARTIFACTS_LINT="$(arts "$TREE" lint)"
check "a record on an older base runs, even when the API's name filter lets it through" 0 \
  "duplicate=false" tree push GH_ARTIFACTS="$(arts bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb test)"
check "a commit in an open, unmerged PR runs" 0 "duplicate=false" \
  tree push GH_PULLS='[{"merged_at":null,"merge_commit_sha":"m1","head":{"sha":"hd"}}]'
check "a PR that merged another commit (the push only contains it) runs" 0 "duplicate=false" \
  tree push GH_PULLS='[{"merged_at":"2026-12-10T10:00:00Z","merge_commit_sha":"m0","head":{"sha":"hd"}}]'
check "a moved base (no record for this tree) runs" 0 "duplicate=false" tree push GH_ARTIFACTS='{"artifacts":[]}'
check "a direct push runs" 0 "duplicate=false" tree push GH_PULLS='[]'
check "a red PR run runs" 0 "duplicate=false" \
  tree push GH_RUN='{"event":"pull_request","conclusion":"failure","path":".github/workflows/ci.yml"}'
check "every read failing runs CI, and the job stays green" 0 "duplicate=false" tree push GH_FAIL_ALL=1
check "a schedule run never skips" 0 "duplicate=false" tree schedule
check "a pull_request run answers, and records nothing, in the tested-tree job" 0 "duplicate=false" tree pull_request
check_absent "...no record from the answering job" 0 "record=" cat "$TMP/out"

# ---- the action: recording (a step in a tied job) ------------------------------
# A real checkout: a repository whose HEAD tree is known.
git init -q "$TMP/co"
git -C "$TMP/co" -c user.name=t -c user.email=t@t commit -q --allow-empty -m one
CO_TREE="$(git -C "$TMP/co" rev-parse 'HEAD^{tree}')"
record() { tree pull_request RECORD=true RECORD_PATH="$TMP/co" "$@"; }
check "a job that checked out the merge ref's tree records it, for its own job" 0 "record=$CO_TREE-test" record GH_TREE="$CO_TREE"
check "...in a file the artifact uploads" 0 "tree $CO_TREE" cat "$TMP/ceremony-tested-tree-test.txt"
check "...reading only the merge commit" 0 "api repos/o/r/git/commits/m1 --jq .tree.sha" cat "$TMP/record"
record GH_TREE="$TREE" >/dev/null
check_absent "a job that checked out another tree (the PR head) records nothing" 0 "record=" cat "$TMP/out"
record GH_TREE="$CO_TREE" RECORD_PATH="$TMP/nowhere" >/dev/null
check_absent "an unreadable checkout records nothing" 0 "record=" cat "$TMP/out"
record GH_TREE= >/dev/null
check_absent "an unread merge tree records nothing" 0 "record=" cat "$TMP/out"
record GH_TREE="not-a-tree" >/dev/null
check_absent "...nor does an answer that is not a tree SHA" 0 "record=" cat "$TMP/out"
tree push RECORD=true RECORD_PATH="$TMP/co" GH_TREE="$CO_TREE" >/dev/null
check_absent "a push records nothing" 0 "record=" cat "$TMP/out"
record GH_TREE="$CO_TREE" GITHUB_JOB='a b' >/dev/null
check_absent "an odd job id records nothing" 0 "record=" cat "$TMP/out"
record GH_TREE="$CO_TREE" RECORD_MATRIX='{"os":"a","node":20}' >/dev/null
LEG_A="$(grep '^record=' "$TMP/out")"
record GH_TREE="$CO_TREE" RECORD_MATRIX='{"node":20,"os":"a"}' >/dev/null
check "a matrix leg's record names its values (key order aside)" 0 "$LEG_A" cat "$TMP/out"
check "...beyond the job id" 0 "record=$CO_TREE-test-m" cat "$TMP/out"
record GH_TREE="$CO_TREE" RECORD_MATRIX='{"os":"b","node":20}' >/dev/null
check_absent "...so another leg cannot stand for it" 0 "$LEG_A" cat "$TMP/out"
record GH_TREE="$CO_TREE" RECORD_MATRIX='null' >/dev/null
check "a job with no matrix records under its id alone" 0 "record=$CO_TREE-test" cat "$TMP/out"
check_absent "...with no leg suffix" 0 "record=$CO_TREE-test-m" cat "$TMP/out"

# ---- the wiring: the guide's snippet and ceremony's own CI --------------------
GUIDE="$ROOT/docs/CONSUMERS.md"
CI="$ROOT/.github/workflows/ci.yml"
block_after() {
  awk -v lead="$1" '$0 ~ lead { armed = 1; next }
       armed && /^```yaml$/ { inblock = 1; next }
       inblock && /^```$/ { exit }
       inblock' "$GUIDE"
}
block_after '^right after its checkout\. The post-merge duplicate is skipped:$' >"$TMP/wiring.yml"
check "the guide wires the tested-tree job" 0 "uses: heavy-duty/ceremony/actions/tested-tree@<pinned-tag>" cat "$TMP/wiring.yml"
# gating_faults FILE → one line per job that breaks the rules, nothing when sound:
#   a job whose if: drops success() (!cancelled/always) must need tested-tree alone;
#   tested-tree itself must carry continue-on-error: true.
gating_faults() {
  awk '
    function flush() {
      if (job == "") return
      if (job == "tested-tree" && !coe) print job ": no continue-on-error: true"
      if (relaxed && needs != "tested-tree") print job ": drops success() but needs [" needs "]"
    }
    /^jobs:/ { on = 1; next }
    on && /^  [a-z][a-z0-9_-]*:$/ { flush(); job = $1; sub(/:$/, "", job); needs = ""; relaxed = 0; coe = 0; next }
    on && /^    needs: / { needs = $0; sub(/^    needs: /, "", needs); gsub(/[][ ]/, "", needs) }
    on && /^    if: .*(!cancelled\(\)|always\(\))/ { relaxed = 1 }
    on && /^    continue-on-error: true/ { coe = 1 }
    END { flush() }' "$1"
}
printf 'jobs:\n' >"$TMP/guide-jobs.yml"
cat "$TMP/wiring.yml" >>"$TMP/guide-jobs.yml"
check "the guide's snippet gates soundly" 0 "" gating_faults "$TMP/guide-jobs.yml"
check "...and the lint sees it: the snippet says !cancelled() on a tested-tree-only root job" 0 \
  "if: \${{ !cancelled() && github.event.pull_request.draft != true && needs.tested-tree.outputs.duplicate != 'true' }}" \
  cat "$TMP/wiring.yml"
cat >"$TMP/aggregator.yml" <<'YML'
jobs:
  all-green:
    needs: [lint, test, tested-tree]
    if: ${{ !cancelled() && needs.tested-tree.outputs.duplicate != 'true' }}
YML
check "an aggregator that drops success() over other needs is caught" 0 "all-green: drops success() but needs [lint,test,tested-tree]" \
  gating_faults "$TMP/aggregator.yml"
sed '/^    continue-on-error: true$/d' "$CI" >"$TMP/ci-no-coe.yml"
check "a tested-tree job without continue-on-error is caught" 0 "tested-tree: no continue-on-error: true" \
  gating_faults "$TMP/ci-no-coe.yml"
check "ceremony's own CI gates soundly" 0 "" gating_faults "$CI"
# Every job of ceremony's CI but tested-tree is a tied root job or runs on
# pull requests only; and every tied job keeps !cancelled(), whose loss would
# let a failed tested-tree skip a required check.
untied() {
  awk '
    function flush() {
      if (job == "" || job == "tested-tree" || pronly) return
      if (!(needs == "tested-tree" && relaxed && dup)) print job
    }
    /^jobs:/ { on = 1; next }
    on && /^  [a-z][a-z0-9_-]*:$/ { flush(); job = $1; sub(/:$/, "", job); needs = ""; relaxed = 0; dup = 0; pronly = 0; next }
    on && /^    needs: / { needs = $0; sub(/^    needs: /, "", needs); gsub(/[][ ]/, "", needs) }
    on && /^    if: .*!cancelled\(\)/ { relaxed = 1 }
    on && /^    if: .*needs\.tested-tree\.outputs\.duplicate != .true./ { dup = 1 }
    on && /^    if: github\.event_name == .pull_request./ { pronly = 1 }
    END { flush() }' "$1"
}
check "every job of ceremony's CI is tied to tested-tree or runs on pull requests only" 0 "" untied "$CI"
sed 's/!cancelled() && //' "$CI" >"$TMP/ci-no-cancelled.yml"
check "...and dropping !cancelled() from them is caught" 0 "test" untied "$TMP/ci-no-cancelled.yml"
check "ceremony's CI runs the base branch's copy of the action, not the PR's" 0 \
  "uses: ./ceremony-base/actions/tested-tree" cat "$CI"
check "...checked out at the base" 0 "ref: \${{ github.event.pull_request.base.sha || github.sha }}" cat "$CI"
check "the action uploads with a SHA-pinned upload-artifact" 0 "actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7.0.2" \
  cat "$ROOT/actions/tested-tree/action.yml"
check "neither of the action's steps can fail the job" 0 "2" grep -c '^      continue-on-error: true$' "$ROOT/actions/tested-tree/action.yml"
check "the action checks out nothing" 1 "" grep -n 'actions/checkout' "$ROOT/actions/tested-tree/action.yml" "$ROOT/actions/tested-tree/run.sh"
check "the guide's snippet opts in" 0 "# tested-tree: merge-ref" cat "$TMP/wiring.yml"
check "...and its tied job records after its checkout" 0 "$(printf '%s\n' \
  '      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0' \
  '      # The tree this job checked out, recorded when it is the merge ref'"'"'s.' \
  '      - uses: heavy-duty/ceremony/actions/tested-tree@<pinned-tag>' \
  '        with:' \
  '          record: "true"')" cat "$TMP/wiring.yml"
check "...and scans clean: opted in, one tied job, no taint" 0 "$(printf 'opt-in\ntied test')" \
  bash -c '. "$1"; tested_tree_scan <"$2"' _ "$ROOT/lib/tested-tree.sh" "$TMP/wiring.yml"
check "ceremony's CI opts in, and every tied job records after its checkout" 0 "$(printf 'opt-in\ntied test\ntied self-guards\ntied action-exercise\ntied docs-sync-exercise')" \
  bash -c '. "$1"; tested_tree_scan <"$2"' _ "$ROOT/lib/tested-tree.sh" "$CI"
check "...and three of them use ceremony's own local actions, so ceremony's CI does not skip yet" 0 \
  "$(printf 'taint self-guards uses a local action\ntaint action-exercise uses a local action\ntaint docs-sync-exercise uses a local action')" \
  bash -c '. "$1"; tested_tree_scan <"$2"' _ "$ROOT/lib/tested-tree.sh" "$CI"
check "the docs-sync record step reads the checkout it tested (ceremony-src)" 0 "$(printf '%s\n' \
  '      - uses: ./ceremony-src/actions/tested-tree' '        with:' '          record: "true"' '          path: ceremony-src')" cat "$CI"
check "the tested-tree job answers no in a step of its own while the base has no action" 0 \
  "if: steps.present.outputs.present == 'yes'" cat "$CI"
check "...and its output falls back to that answer" 0 "duplicate: \${{ steps.tree.outputs.duplicate || steps.present.outputs.duplicate }}" cat "$CI"
records_missing() { # $1 = workflow → each tied job with no record step
  awk '
    function flush() { if (job != "" && tied && !rec) print job }
    /^jobs:/ { on = 1; next }
    on && /^  [a-z][a-z0-9_-]*:$/ { flush(); job = $1; sub(/:$/, "", job); tied = 0; rec = 0; next }
    on && /needs\.tested-tree\.outputs\.duplicate/ { tied = 1 }
    on && /^          record: "true"$/ { rec = 1 }
    END { flush() }' "$1"
}
check "...none of them without one" 0 "" records_missing "$CI"
check "the guide names the jobs that must not be tied" 0 "**Jobs that must not be tied**" cat "$GUIDE"

summary
