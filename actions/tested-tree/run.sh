#!/usr/bin/env bash
set -euo pipefail

# The composite action's executable boundary (#645). It gathers the facts
# lib/tested-tree.sh decides on, through the API; it checks out nothing. With
# RECORD=true (a step in a tied job, after that job's own checkout) it names
# the tree the job checked out, when that is the merge ref's; otherwise, on a
# push, it writes `duplicate` to the step's outputs. A read that fails is a fact
# that could not be established, and every such fact answers
# duplicate=false: CI runs.

# shellcheck source=lib/tested-tree.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../lib/tested-tree.sh"

: "${GITHUB_REPOSITORY:?}" "${GITHUB_EVENT_NAME:?}" "${GITHUB_SHA:?}" "${GITHUB_OUTPUT:?}"
repo="$GITHUB_REPOSITORY"
say() { printf 'tested-tree: %s\n' "$*"; }

tree_of() { # $1 = commit → its tree SHA, or nothing
  gh api "repos/$repo/git/commits/$1" --jq '.tree.sha' 2>/dev/null || true
}

# Record mode: a step in a tied job, after its checkout. It records the tree
# the job actually checked out, and only when that is the merge ref's tree:
# a job that tested anything else (the pull request's head, another ref)
# records nothing, so a merge never skips it.
if [ "${RECORD:-}" = true ]; then
  if [ "$GITHUB_EVENT_NAME" != pull_request ]; then
    say "records only on a pull_request run; nothing recorded"
    exit 0
  fi
  local_tree="$(git -C "${RECORD_PATH:-.}" rev-parse 'HEAD^{tree}' 2>/dev/null || true)"
  merge_tree="$(tree_of "$GITHUB_SHA")"
  if ! [[ "$merge_tree" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]]; then
    say "the merge ref's tree is unread — nothing recorded, so a merge of this head re-runs this job"
    exit 0
  fi
  if [ "$local_tree" != "$merge_tree" ]; then
    say "this job checked out tree ${local_tree:-(none)}, not the merge ref's $merge_tree — nothing recorded, so a merge re-runs it"
    exit 0
  fi
  case "${GITHUB_JOB:-}" in
    "" | *[!A-Za-z0-9_-]*) say "this job's id is unread — nothing recorded"; exit 0 ;;
  esac
  # A matrix leg names its values too (the caller passes toJSON(matrix)),
  # so one leg's record can never stand for another's.
  leg=""
  case "${RECORD_MATRIX:-}" in
    "" | null | "{}") ;;
    *) leg="-m$(printf '%s' "$RECORD_MATRIX" | jq -cS . 2>/dev/null | sha256sum | cut -c1-16)" ;;
  esac
  file="${RUNNER_TEMP:-/tmp}/ceremony-tested-tree-$GITHUB_JOB$leg.txt"
  printf 'tree %s\nmerge %s\njob %s\nmatrix %s\n' "$merge_tree" "$GITHUB_SHA" "$GITHUB_JOB" "${RECORD_MATRIX:-}" >"$file"
  {
    echo "record=$merge_tree-$GITHUB_JOB$leg"
    echo "record-file=$file"
  } >>"$GITHUB_OUTPUT"
  say "recording tree $merge_tree for job $GITHUB_JOB; the run's own conclusion says whether it passed"
  exit 0
fi

case "$GITHUB_EVENT_NAME" in
  push) ;;
  *)
    echo "duplicate=false" >>"$GITHUB_OUTPUT"
    say "a $GITHUB_EVENT_NAME run is never a post-merge duplicate"
    exit 0
    ;;
esac

# GITHUB_WORKFLOW_REF is owner/repo/.github/workflows/<file>@<ref>.
OWN_PATH="${GITHUB_WORKFLOW_REF:-}"
OWN_PATH="${OWN_PATH#"$repo"/}"
OWN_PATH="${OWN_PATH%%@*}"
case "$OWN_PATH" in .github/workflows/*) ;; *) OWN_PATH="" ;; esac

CATEGORY=""
SCAN=""
if [ -n "$OWN_PATH" ] && workflow="$(gh api -H "Accept: application/vnd.github.raw+json" \
  "repos/$repo/contents/$OWN_PATH?ref=$GITHUB_SHA" 2>/dev/null)"; then
  CATEGORY="${workflow%%$'\n'*}"
  CATEGORY="${CATEGORY%$'\r'}"
  SCAN="$(tested_tree_scan <<<"$workflow")"
fi

PUSH_TREE="$(tree_of "$GITHUB_SHA")"
# The filter is passed through the environment, never spliced into the program.
MERGED_HEAD="$(PUSHED="$GITHUB_SHA" gh api "repos/$repo/commits/$GITHUB_SHA/pulls" \
  --jq '[.[] | select(.merged_at != null and .merge_commit_sha == env.PUSHED) | .head.sha] | first // empty' \
  2>/dev/null || true)"

# One line per artifact the name filter returns, for each tied job, carrying
# the artifact's own name: the decision compares it with the pushed tree and
# the job itself rather than trusting the API's filter alone.
CANDIDATES=""
if [ -n "$PUSH_TREE" ] && [ -n "$MERGED_HEAD" ]; then
  while read -r job; do
    [ -n "$job" ] || continue
    while read -r art_name run_id run_head expired; do
      [ -n "${run_id:-}" ] || continue
      [ "$run_head" = "$MERGED_HEAD" ] || continue
      if run="$(gh api "repos/$repo/actions/runs/$run_id" \
        --jq '"\(.event) \(.conclusion) \(.path)"' 2>/dev/null)"; then
        CANDIDATES+="$art_name $run_id $run_head $run $expired"$'\n'
      fi
    done < <(gh api -X GET "repos/$repo/actions/artifacts" \
      -f name="ceremony-tested-tree-$PUSH_TREE-$job" -f per_page=100 \
      --jq '.artifacts[] | "\(.name) \(.workflow_run.id) \(.workflow_run.head_sha) \(.expired)"' 2>/dev/null || true)
  done < <(sed -n 's/^tied //p' <<<"$SCAN")
fi

export EVENT=push CATEGORY SCAN PUSH_TREE MERGED_HEAD OWN_PATH CANDIDATES
answer="$(tested_tree_decide)"
printf '%s\n' "$answer" | sed -n 's/^reason: /tested-tree: /p'
printf '%s\n' "$answer" | grep -E '^duplicate=(true|false)$' >>"$GITHUB_OUTPUT"
