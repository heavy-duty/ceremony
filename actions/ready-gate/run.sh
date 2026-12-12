#!/usr/bin/env bash
set -euo pipefail

# The composite action's executable boundary (#645). It gathers the facts
# lib/ready-gate.sh decides on and performs the one write, the draft
# conversion. Every fact comes from the event payload or the API; nothing is
# checked out, so the write token of pull_request_target and workflow_run
# never meets the pull request's code. Payload strings a fork controls (the
# branch name, the run's title) are read with jq and passed as arguments,
# never spliced into a command or an expression.
#
# DRY_RUN=1 narrates the conversion instead of making it.
#
# The conversion is made with this job's GITHUB_TOKEN, and GitHub starts no
# workflow run from an event that token raises: the converted_to_draft event
# wakes nothing, so a conversion cannot feed back into another conversion or
# into CI.

# shellcheck source=lib/ready-gate.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../lib/ready-gate.sh"

say() { printf 'ready-gate: %s\n' "$*"; }
# SWEEP_WORKFLOW (the action's sweep-workflow input) names the caller to
# dispatch after a conversion, so the state:* labels follow the draft in the
# same job rather than at the next event (empty: dispatch nothing).
die() {
  printf 'ready-gate: %s\n' "$*" >&2
  exit 1
}

: "${GITHUB_REPOSITORY:?}" "${GITHUB_EVENT_NAME:?}" "${GITHUB_EVENT_PATH:?}"
repo="$GITHUB_REPOSITORY"
owner="${repo%%/*}"
name="${repo#*/}"
payload="$GITHUB_EVENT_PATH"

iso_to_epoch() { # $1 = ISO-8601 or empty/null → epoch seconds, or empty
  case "${1:-}" in "" | null) return 0 ;; esac
  date -d "$1" +%s 2>/dev/null || true
}

# The default branch's labels.conf: the workflow running this came from the
# default branch too, so the setting and the machinery are read at one ref.
branch="$(jq -r '.repository.default_branch // empty' "$payload")"
[ -n "$branch" ] || die "the event carries no default branch"
conf="$(mktemp)"
trap 'rm -f "$conf"' EXIT
gh api -H "Accept: application/vnd.github.raw+json" \
  "repos/$repo/contents/.github/labels.conf?ref=$branch" >"$conf" ||
  die "cannot read .github/labels.conf on $branch"
CI_MODE="$(conf_ci "$conf")" || exit 1
export CI_MODE
if [ "$CI_MODE" != ready ]; then
  say "keep: ci=$CI_MODE — nothing to gate"
  exit 0
fi

# pr_facts N — the pull request as it stands now, and its newest ready moment:
# the newest ReadyForReviewEvent or ReopenedEvent, each of which starts CI.
pr_facts() {
  local facts
  # GraphQL variables are literal API syntax; the shell must not expand them.
  # shellcheck disable=SC2016
  facts="$(gh api graphql \
    -f query='query($owner: String!, $name: String!, $number: Int!) {
      repository(owner: $owner, name: $name) {
        pullRequest(number: $number) {
          id state isDraft headRefOid
          timelineItems(last: 20, itemTypes: [READY_FOR_REVIEW_EVENT, REOPENED_EVENT]) {
            nodes {
              ... on ReadyForReviewEvent { createdAt }
              ... on ReopenedEvent { createdAt }
            }
          }
        }
      }
    }' \
    -F owner="$owner" -F name="$name" -F number="$1")" ||
    die "cannot read pull request #$1"
  PR_ID="$(jq -r '.data.repository.pullRequest.id // empty' <<<"$facts")"
  PR_STATE="$(jq -r '.data.repository.pullRequest.state // empty' <<<"$facts")"
  PR_DRAFT="$(jq -r '.data.repository.pullRequest.isDraft | if . == null then empty else tostring end' <<<"$facts")"
  PR_HEAD="$(jq -r '.data.repository.pullRequest.headRefOid // empty' <<<"$facts")"
  READY_AT="$(iso_to_epoch "$(jq -r '[.data.repository.pullRequest.timelineItems.nodes[]?.createdAt // empty] | max // empty' <<<"$facts")")"
  if [ -z "$PR_ID" ] || [ -z "$PR_STATE" ] || [ -z "$PR_DRAFT" ] || [ -z "$PR_HEAD" ]; then
    die "pull request #$1 read back incomplete"
  fi
  export PR_STATE PR_DRAFT PR_HEAD READY_AT
}

# open_pr_at SHA — the open pull request whose head is SHA, or nothing. A
# fork's run carries no pull_requests entry, so the commit's own pull requests
# are asked next, then the head branch the run names.
open_pr_at() {
  local sha="$1" n
  n="$(jq -r --arg h "$sha" \
    '[.workflow_run.pull_requests[]? | select(.head.sha == $h) | .number] | first // empty' "$payload")"
  if [ -z "$n" ]; then
    n="$(gh api "repos/$repo/commits/$sha/pulls" \
      --jq "[.[] | select(.state == \"open\" and .head.sha == \"$sha\") | .number] | first // empty" \
      2>/dev/null || true)"
  fi
  if [ -z "$n" ]; then
    local head_owner head_branch
    head_owner="$(jq -r '.workflow_run.head_repository.owner.login // empty' "$payload")"
    head_branch="$(jq -r '.workflow_run.head_branch // empty' "$payload")"
    if [ -n "$head_owner" ] && [ -n "$head_branch" ]; then
      n="$(gh api -X GET "repos/$repo/pulls" -f state=open -f head="$head_owner:$head_branch" \
        --jq "[.[] | select(.head.sha == \"$sha\") | .number] | first // empty" \
        2>/dev/null || true)"
    fi
  fi
  printf '%s\n' "$n"
}

PR_NUMBER=""
case "$GITHUB_EVENT_NAME" in
  pull_request_target)
    action="$(jq -r '.action // empty' "$payload")"
    if [ "$action" != synchronize ]; then
      say "keep: a $action event is not a push"
      exit 0
    fi
    PR_NUMBER="$(jq -r '.pull_request.number // empty' "$payload")"
    EVENT_HEAD="$(jq -r '.pull_request.head.sha // empty' "$payload")"
    # When the push happened: this run's own creation, which the push's event
    # caused and a rerun never moves — never the payload's updated_at, which
    # any edit to the pull request moves. Unread, the order is unknown, and
    # an unknown order converts.
    PUSHED_AT=""
    if [ -n "${GITHUB_RUN_ID:-}" ]; then
      PUSHED_AT="$(iso_to_epoch "$(gh api "repos/$repo/actions/runs/$GITHUB_RUN_ID" --jq '.created_at' 2>/dev/null || true)")"
    fi
    [ -n "$PR_NUMBER" ] || die "the event carries no pull request number"
    export EVENT_HEAD PUSHED_AT
    pr_facts "$PR_NUMBER"
    decision="$(ready_gate_push)" || exit 1
    ;;
  workflow_run)
    RUN_EVENT="$(jq -r '.workflow_run.event // empty' "$payload")"
    RUN_CONCLUSION="$(jq -r '.workflow_run.conclusion // empty' "$payload")"
    RUN_HEAD="$(jq -r '.workflow_run.head_sha // empty' "$payload")"
    # The run's creation, not its start: a rerun of an earlier ready moment's
    # run starts now but was created then, and it is that moment's verdict.
    RUN_STARTED_AT="$(iso_to_epoch "$(jq -r '.workflow_run.created_at // empty' "$payload")")"
    export RUN_EVENT RUN_CONCLUSION RUN_HEAD RUN_STARTED_AT
    if [ "$RUN_EVENT" = pull_request ] && ready_gate_is_red "$RUN_CONCLUSION"; then
      PR_NUMBER="$(open_pr_at "$RUN_HEAD")"
      [ -z "$PR_NUMBER" ] || pr_facts "$PR_NUMBER"
    fi
    export PR_NUMBER
    decision="$(ready_gate_red)" || exit 1
    ;;
  *)
    say "keep: a $GITHUB_EVENT_NAME event is neither a push nor a completed run"
    exit 0
    ;;
esac

if [ "$decision" != convert ]; then
  say "#${PR_NUMBER:-?}: $decision"
  exit 0
fi
if [ -n "${DRY_RUN:-}" ]; then
  say "#$PR_NUMBER: DRY_RUN: would convert to draft"
  exit 0
fi
# refuse_loudly WHY — the conversion did not happen. Say so on the pull
# request, once per head, and fail the job: a refused write that only logged
# would leave a ready pull request over an untested head with nobody told.
refuse_loudly() {
  local head="${PR_HEAD:-}" marker
  marker="<!-- ready-gate:refused:$head -->"
  if ! gh api --paginate "repos/$repo/issues/$PR_NUMBER/comments?per_page=100" --jq '.[].body' 2>/dev/null |
    grep -qF "$marker"; then
    gh api "repos/$repo/issues/$PR_NUMBER/comments" -f body="$marker
⚠️ **ready-gate could not return this pull request to draft** at \`$head\`: $1

CI on ready (\`ci=ready\`) needs it drafted: CI has not run on this head as it stands ready. Convert it by hand (\`gh pr ready $PR_NUMBER --undo\`), and check the token the housekeeping caller's \`ready-gate\` job uses." >/dev/null 2>&1 ||
      echo "::warning::ready-gate: could not comment on #$PR_NUMBER either" >&2
  fi
  die "#$PR_NUMBER: could not convert to draft: $1"
}

# shellcheck disable=SC2016
if ! converted="$(gh api graphql \
  -f query='mutation($id: ID!) {
    convertPullRequestToDraft(input: {pullRequestId: $id}) { pullRequest { isDraft } }
  }' \
  -f id="$PR_ID" 2>&1)"; then
  refuse_loudly "the API refused the mutation: $(printf '%s' "$converted" | tr '\n' ' ' | cut -c1-300)"
fi
# A mutation can answer without converting; the answer is read, not assumed.
if [ "$(jq -r '.data.convertPullRequestToDraft.pullRequest.isDraft // false' <<<"$converted" 2>/dev/null)" != true ]; then
  refuse_loudly "the API answered, but the pull request is not a draft: $(printf '%s' "$converted" | tr '\n' ' ' | cut -c1-300)"
fi
case "$GITHUB_EVENT_NAME" in
  pull_request_target) say "#$PR_NUMBER: converted to draft — a push landed on the ready head $EVENT_HEAD; mark it ready to run CI" ;;
  *) say "#$PR_NUMBER: converted to draft — the run on the ready head $RUN_HEAD concluded $RUN_CONCLUSION" ;;
esac
# The labels follow the draft now rather than at the next event: a conversion
# made with GITHUB_TOKEN raises no event that would wake the sweep.
if [ -n "${SWEEP_WORKFLOW:-}" ]; then
  gh workflow run "$SWEEP_WORKFLOW" -R "$repo" -f bootstrap=no >/dev/null 2>&1 ||
    echo "::warning::ready-gate: converted #$PR_NUMBER, but could not dispatch $SWEEP_WORKFLOW; its labels follow at the next sweep" >&2
fi
