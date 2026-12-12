#!/usr/bin/env bash
# The one housekeeping caller (#644): the stub docs/CONSUMERS.md publishes and
# ceremony's own self-housekeeping.yml are the same workflow but for the
# dogfood's local `uses:` form, and the stub's shape carries the properties
# the merge rests on — stable check names, per-job grants, a dispatch that
# cannot loop. set -u, not -e: failures are behavior for the harness to read.
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=test/harness.sh
. "$ROOT/test/harness.sh"

GUIDE="$ROOT/docs/CONSUMERS.md"
SELF="$ROOT/.github/workflows/self-housekeeping.yml"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

stub() {
  awk '/^The complete housekeeping caller, `\.github\/workflows\/housekeeping\.yml`:$/ { armed = 1; next }
       armed && /^```yaml$/ { inblock = 1; next }
       inblock && /^```$/ { exit }
       inblock' "$GUIDE"
}
stub >"$TMP/stub.yml"
check "the guide publishes the housekeeping stub" 0 "name: housekeeping" cat "$TMP/stub.yml"
check "the stub's first line is its category" 0 "# category: housekeeping" head -n 1 "$TMP/stub.yml"

# CI on ready (#645): the guide's overlay for a ci=ready repository — one
# trigger for the caller's on:, one job for its jobs: — each the yaml block
# after its lead-in line. This repository runs ci=ready, so its dogfood is the
# stub with the overlay applied.
overlay() { # $1 = the lead-in line, as a regex
  awk -v lead="$1" '$0 ~ lead { armed = 1; next }
       armed && /^```yaml$/ { inblock = 1; next }
       inblock && /^```$/ { exit }
       inblock' "$GUIDE"
}
# shellcheck disable=SC2016 # backticks are literal Markdown, matched as text
overlay '^its `on:`, naming every covered workflow by its `name:`:$' >"$TMP/on-overlay.yml"
# shellcheck disable=SC2016 # backticks are literal Markdown, matched as text
overlay '^and the job to its `jobs:`:$' >"$TMP/job-overlay.yml"
check "the guide publishes the ci=ready trigger overlay" 0 "  workflow_run:" cat "$TMP/on-overlay.yml"
check "the guide publishes the ci=ready job overlay" 0 "  ready-gate:" cat "$TMP/job-overlay.yml"
with_overlay() { # the stub with the trigger at the end of on: and the job at the end
  awk -v on="$TMP/on-overlay.yml" '
    /^permissions: \{\}$/ && !done { while ((getline l < on) > 0) print l; done = 1 }
    { print }' "$1"
  cat "$TMP/job-overlay.yml"
}
with_overlay "$TMP/stub.yml" >"$TMP/stub-ready.yml"

# The dogfood is the stub with exactly three deviations: every reusable call
# is local and unpinned, the sweep it dispatches is its own filename, and the
# guards run their actions from the base branch's checkout. Comments are free.
as_dogfood() {
  awk '
    /^      - uses: heavy-duty\/ceremony\/actions\/ready-gate@<pinned-tag>$/ {
      print "      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0"
      print "      - uses: ./actions/ready-gate"
      next
    }
    /^      - uses: heavy-duty\/ceremony\/actions\/refs-not-closing@<pinned-tag>$/ {
      print "      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0"
      print "      - uses: ./actions/refs-not-closing"
      next
    }
    /^      - uses: heavy-duty\/ceremony\/actions\/release-label@<pinned-tag>$/ {
      print "      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0"
      print "      - uses: ./actions/release-label"
      next
    }
    { sub(/uses: heavy-duty\/ceremony\/\.github\/workflows\//, "uses: ./.github/workflows/")
      sub(/@<pinned-tag>$/, "")
      sub(/sweep_workflow: housekeeping\.yml$/, "sweep_workflow: self-housekeeping.yml")
      print }
  ' "$1"
}
uncommented() { grep -vE '^[[:space:]]*#' "$1" | sed 's/[[:space:]]#.*$//'; }
as_dogfood "$TMP/stub-ready.yml" >"$TMP/expected.yml"
uncommented "$TMP/expected.yml" >"$TMP/expected.bare"
uncommented "$SELF" >"$TMP/self.bare"
check "self-housekeeping.yml is the stub with the ci=ready overlay, but for the dogfood deviations" 0 "" \
  diff -u "$TMP/expected.bare" "$TMP/self.bare"
sed 's/review_request_removed, edited/review_request_removed/' "$SELF" >"$TMP/drifted.yml"
uncommented "$TMP/drifted.yml" >"$TMP/drifted.bare"
check "...and a trigger dropped from one side only goes red" 1 "" \
  diff -q "$TMP/expected.bare" "$TMP/drifted.bare"

# Stable check names: a check is named <caller job id> / <called job id>, and
# the four files' names were labels / *, ci-rerun / *, sweep / * and the bare
# refs-not-closing. Renaming a job id renames a check readers key on.
job_ids() { awk '/^jobs:/ { on = 1; next } on && /^  [a-z][a-z-]*:$/ { sub(/:$/, ""); sub(/^  /, ""); print }' "$1" | tr '\n' ' '; }
# release-label (#652) is the release guard's check name, the same name crew's
# engine posts in a driver=crew repository.
check "the stub's job ids are the four files' check-name prefixes, plus release-label" 0 \
  "labels ci-rerun sweep refs-not-closing release-label " job_ids "$TMP/stub.yml"
check "the dogfood's job ids are the same, plus the ci=ready overlay's" 0 \
  "labels ci-rerun sweep refs-not-closing release-label ready-gate " job_ids "$SELF"

# The sweep's SELF_WORKFLOW is this file's own name, and the trigger
# dispatches this file — the two inputs this layout fixes.
check "pr_workflow_name is the caller's own name" 0 "pr_workflow_name: housekeeping" \
  grep -F "      pr_workflow_name: housekeeping" "$TMP/stub.yml"
check "the trigger dispatches this file" 0 "sweep_workflow: housekeeping.yml" \
  grep -F "      sweep_workflow: housekeeping.yml" "$TMP/stub.yml"
check "the dispatch carries the bootstrap input the trigger names" 0 "      bootstrap:" \
  grep -F "      bootstrap:" "$TMP/stub.yml"

# Least privilege: nothing granted at the top, every job its own grant.
check "the stub grants nothing at the top" 0 "permissions: {}" grep -x "permissions: {}" "$TMP/stub.yml"
jobs_without_grant() {
  awk '/^jobs:/ { on = 1; next }
       on && /^  [a-z][a-z-]*:$/ { if (job != "" && !granted) print job; job = $1; granted = 0; next }
       on && /^    permissions:/ { granted = 1 }
       END { if (job != "" && !granted) print job }' "$1"
}
all_granted() { [ -z "$(jobs_without_grant "$1")" ]; }
check "every job names its own grant" 0 "" all_granted "$TMP/stub.yml"
check "every job names its own grant (dogfood)" 0 "" all_granted "$SELF"
awk '!/^    permissions:/' "$TMP/stub.yml" | awk '/^      [a-z-]+: (read|write)/ && prev ~ /^    (permissions:|  [a-z-]+: (read|write))/ {prev=$0; next} {prev=$0; print}' >"$TMP/ungranted.yml"
check "a job stripped of its grant is named" 0 "labels:" jobs_without_grant "$TMP/ungranted.yml"
check "...and fails the predicate" 1 "" all_granted "$TMP/ungranted.yml"
# actions: write is the dispatch (labels) and the rerun (ci-rerun) — the
# sweep reads, the guard holds two reads.
# shellcheck disable=SC2016 # the program runs in the nested shell or awk, not here
check "actions: write is held by the labels and ci-rerun jobs only" 0 "labels: ci-rerun: " \
  bash -c 'awk "/^  [a-z][a-z-]*:\$/ {j=\$1} /actions: write/ {printf \"%s \", j}" "$1"' _ "$TMP/stub.yml"

# Concurrency: per PR or issue, cancelling there, never on the cron or a
# dispatch, and never for the run a rerun-owed label starts.
check "bursts collapse per PR or issue" 0 \
  "github.event.pull_request.number || github.event.issue.number || github.run_id" \
  grep -F "group: housekeeping-" "$TMP/stub.yml"
# Kinds never cancel one another (review rounds 1 and 2): the scope-bearing
# actions, the label/review wake and a body edit each have a group, and a
# rerun-owed label one of its own — on its labeled action only.
group_expr() { sed -n 's/^  group: //p' "$TMP/stub.yml"; }
check "the scope-bearing actions are one kind" 0 \
  "contains(fromJSON('[\"opened\",\"reopened\",\"synchronize\",\"ready_for_review\",\"converted_to_draft\"]'), github.event.action) && 'scope'" \
  group_expr
check "a body edit is its own kind" 0 "github.event.action == 'edited' && 'edited'" group_expr
check "label and review events are the remaining kind" 0 "|| 'label' }}" group_expr
check "a rerun-owed label gets a group no later event shares" 0 \
  "github.event.action == 'labeled' && github.event.label.name == 'rerun-owed' && format('rerun-{0}', github.run_id)" \
  group_expr
check "non-PR events are grouped by their event name" 0 \
  "github.event_name != 'pull_request_target' && github.event_name ||" group_expr
# Every scope-bearing action in the trigger list is in the scope kind, and
# none of the label/review actions is: the lists cannot drift apart.
scope_kind_matches_triggers() {
  local types kinds t
  types="$(awk '$1 == "pull_request_target:" && NF == 1 {f=1; next} f && /types: /{sub(/.*\[/, ""); sub(/\].*/, ""); print; exit}' "$TMP/stub.yml" | tr -d ' ' | tr ',' '\n')"
  kinds="$(group_expr | sed -n "s/.*fromJSON('\[\([^]]*\)\]').*/\1/p" | tr -d '"' | tr ',' '\n')"
  for t in $kinds; do
    grep -qx "$t" <<<"$types" || { echo "scope kind names $t, which the trigger list lacks"; return 1; }
  done
  for t in labeled unlabeled review_requested review_request_removed edited; do
    ! grep -qx "$t" <<<"$kinds" || { echo "$t is in the scope kind"; return 1; }
  done
  echo consistent
}
check "the scope kind and the trigger list agree" 0 "consistent" scope_kind_matches_triggers
# The approval-latency opt-in widens the guard with the trigger: a review
# run on the PR head with the guard skipped would hide a red guard.
check "the approval note widens the guard's if: with the trigger" 0 \
  "if: github.event_name == 'pull_request_target' || github.event_name == 'pull_request_review'" \
  grep -F "github.event_name == 'pull_request_review'" "$GUIDE"
check "the approval note widens the labels job's if: too" 0 \
  "github.event_name == 'issues' || github.event_name == 'pull_request_review' ||" \
  grep -F "github.event_name == 'pull_request_review'" "$GUIDE"
check "the guide says the migration PR runs no refs guard of its own" 0 \
  "The PR that makes this move runs no refs guard of its own." \
  grep -F "The PR that makes this move runs no refs guard of its own." "$GUIDE"
# The sweep passes the graded names to BOTH graders: labels-reconcile and
# issueflow-reconcile, each in its consumer and its dogfood step. The latter
# reads SELF_WORKFLOW from the ambient caller name, housekeeping.
# shellcheck disable=SC2016 # the GitHub expression is matched literally
check "the graded names reach all four reconcile steps" 0 "4" \
  grep -c 'SELF_GRADED: ${{ inputs.pr_workflow_graded }}' "$ROOT/.github/workflows/labels-sweep.yml"
check "only PR and issue events cancel" 0 \
  "cancel-in-progress: \${{ github.event_name == 'pull_request_target' || github.event_name == 'issues' }}" \
  grep -F "cancel-in-progress:" "$TMP/stub.yml"

# With a real tag in place of the placeholder the stub is a valid workflow.
if command -v actionlint >/dev/null 2>&1; then
  mkdir -p "$TMP/lint/.github/workflows"
  sed 's/@<pinned-tag>/@0.7.13/' "$TMP/stub.yml" >"$TMP/lint/.github/workflows/housekeeping.yml"
  # shellcheck disable=SC2016 # the program runs in the nested shell or awk, not here
  check "the stub at a tag passes actionlint" 0 "" \
    bash -c 'cd "$1" && actionlint .github/workflows/housekeeping.yml' _ "$TMP/lint"
  sed 's/@<pinned-tag>/@0.8.1/' "$TMP/stub-ready.yml" >"$TMP/lint/.github/workflows/housekeeping.yml"
  # shellcheck disable=SC2016 # the program runs in the nested shell, not here
  check "...and so does the stub with the ci=ready overlay" 0 "" \
    bash -c 'cd "$1" && actionlint .github/workflows/housekeeping.yml' _ "$TMP/lint"
elif [ -n "${CEREMONY_REQUIRE_ACTIONLINT:-}" ]; then
  echo "FAIL: CEREMONY_REQUIRE_ACTIONLINT is set but actionlint is missing"
  FAIL=$((FAIL + 1))
fi

summary
