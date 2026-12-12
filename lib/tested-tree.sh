#!/usr/bin/env bash
# lib/tested-tree.sh — no duplicate test CI after a merge (#645). Pure: no git,
# no gh, no network. actions/tested-tree gathers the facts.
#
# A pull_request run tests refs/pull/N/merge: the pull request's head merged
# into its base as the base stood when the run started. When a merge lands on
# the default branch, the new commit's tree is compared with the tree each of
# the merged pull request's jobs RECORDED having tested; equal trees are the
# same content, whatever the commit (a merge commit, a squash or a rebase each
# mint a new SHA over the same tree), so the push's test CI would re-test what
# already passed and is skipped. A base that moved after the pull request's
# run gives a different tree, and CI runs.
#
# Nothing skips unless it asked to and proved it. A workflow opts in with a
# `# tested-tree: merge-ref` line, and every job tied to the answer records,
# after its checkout, the tree it actually checked out (`git rev-parse
# HEAD^{tree}`), and only when that is the merge ref's tree: a job that
# checked out the pull request's head records nothing, so it never skips. A
# tied job whose steps can differ between the pull request and the push (an
# event, a ref or a secret in it, or a reusable workflow) refuses the skip
# for the whole workflow. Under-skipping is the safe side.
#
# Every doubt runs CI. A fact that could not be read, a push no pull request
# explains, a workflow that is not a test or guard workflow, a run that did
# not succeed or an artifact past its retention: each answers duplicate=false.
# Release, build and deploy are never skipped: the answer is false for any
# workflow whose first line is not `# category: test` or `# category: guard`.
#
# The run that counts is the merged pull request's own successful run of
# this same workflow, the run the merge gate (the sweep, or crew's engine;
# no branch protection is assumed) already accepted as the merge's proof.
# Its records are written by that run's own jobs (docs/CONSUMERS.md).

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -euo pipefail
else
  set -u
fi

# tested_tree_scan — a workflow file on stdin → its opt-in, the jobs a
# duplicate push would skip, and why any of them might run differently on a
# push. A best-effort lint over the YAML text, not a parser and not a
# guarantee; it errs toward refusing the skip.
#   opt-in                  the file carries `# tested-tree: merge-ref`
#   tied <job>              a job a duplicate push skips: one whose text reads
#                           the tested-tree answer, or one that needs such a
#                           job (it skips with it), transitively
#   taint <job> <why>       a skipped job that may run differently on a push
#   taint workflow <why>    workflow-level env or defaults that may
tested_tree_scan() {
  awk '
    function strip(l) { sub(/\r$/, "", l); if (l ~ /^[ \t]*#/) return ""; sub(/[ \t]+#.*$/, "", l); return l }
    function indent(l) { match(l, /^[ \t]*/); return RLENGTH }
    function unquote(k) { gsub(/^["\047]|["\047]$/, "", k); return k }
    function why_of(code) {
      if (code ~ /github\.event_name|github\[|toJSON\(github/) return "reads the event name or the whole context"
      if (code ~ /github\.(ref|ref_name|ref_type|ref_protected|base_ref|head_ref)([^A-Za-z_]|$)/) return "reads a git ref of the event"
      if (code ~ /github\.event\./ && code !~ /github\.event\.pull_request\.draft/) return "reads the event payload"
      if (code ~ /\$\{?GITHUB_(EVENT_NAME|EVENT_PATH|REF|REF_NAME|REF_TYPE|REF_PROTECTED|HEAD_REF|BASE_REF)([^A-Za-z_]|$)/) return "reads the event from the environment"
      if (code ~ /secrets\./ || code ~ /env\.[A-Za-z0-9_]*SECRET/) return "reads a secret"
      if (code ~ /vars\./) return "reads a configuration variable"
      return ""
    }
    { line = strip($0) }
    line ~ /^#?[ \t]*$/ && $0 ~ /^#[ \t]*tested-tree:[ \t]*merge-ref[ \t]*\r?$/ { print "opt-in"; next }
    line ~ /^[ \t]*$/ { next }
    # Top level.
    indent(line) == 0 {
      top = line; sub(/:.*$/, "", top); top = unquote(top)
      injobs = (top == "jobs"); inwf = (top == "env" || top == "defaults")
      if (inwf) { rest = line; sub(/^[^:]*:/, "", rest); w = why_of(rest); if (w != "" && wfwhy == "") wfwhy = w }
      jobindent = -1; job = ""
      next
    }
    inwf { w = why_of(line); if (w != "" && wfwhy == "") wfwhy = w; next }
    !injobs { next }
    # Under jobs: the first key sets the job indent.
    jobindent < 0 { jobindent = indent(line) }
    indent(line) == jobindent {
      job = line; sub(/^[ \t]*/, "", job); sub(/:.*$/, "", job); job = unquote(job)
      order[++n] = job; keyindent = -1; sub_ = ""
      next
    }
    job == "" { next }
    {
      ind = indent(line); body = line; sub(/^[ \t]*/, "", body)
      if (keyindent < 0) keyindent = ind
      if (ind == keyindent) {
        sub_ = body; sub(/:.*$/, "", sub_)
        rest = body; sub(/^[^:]*:[ \t]*/, "", rest)
        if (sub_ == "needs") { needs[job] = needs[job] " " rest }
        if (sub_ == "uses" && !(job in taint)) taint[job] = "calls a reusable workflow"
        if ((sub_ == "strategy" || sub_ == "matrix") && !(job in taint)) taint[job] = "is a matrix job (its legs record one name)"
        if (sub_ == "environment" && !(job in taint)) taint[job] = "runs in an environment (its secrets and variables)"
      } else if (sub_ == "needs") {
        needs[job] = needs[job] " " body
      }
      if (sub_ == "concurrency") next
      if (body ~ /needs\.tested-tree\.outputs\.duplicate|needs\[["\047]tested-tree["\047]\]/) gated[job] = 1
      if (body ~ /^-?[ \t]*uses:[ \t]*\.\// && body !~ /actions\/tested-tree[ \t]*$/ && !(job in taint))
        taint[job] = "uses a local action"
      w = why_of(body); if (w != "" && !(job in taint)) taint[job] = w
    }
    END {
      for (i = 1; i <= n; i++) if (order[i] in gated) skip[order[i]] = 1
      changed = 1
      while (changed) {
        changed = 0
        for (i = 1; i <= n; i++) {
          j = order[i]; if (j in skip) continue
          list = needs[j]; gsub(/[][,"\047]/, " ", list)
          k = split(list, parts, /[ \t]+/)
          for (m = 1; m <= k; m++) if (parts[m] != "" && (parts[m] in skip)) { skip[j] = 1; changed = 1; break }
        }
      }
      for (i = 1; i <= n; i++) if (order[i] in skip) print "tied " order[i]
      for (i = 1; i <= n; i++) if ((order[i] in skip) && (order[i] in taint)) print "taint " order[i] " " taint[order[i]]
      if (wfwhy != "") print "taint workflow " wfwhy
    }'
}

# tested_tree_decide — facts in the environment:
#   EVENT        the event this run answers (push is the only one that skips)
#   CATEGORY     this workflow file's first line
#   SCAN         tested_tree_scan's output for this workflow file
#   PUSH_TREE    the pushed commit's tree; empty when unread
#   MERGED_HEAD  the head SHA of the pull request whose merge is the pushed
#                commit; empty when none, or unread
#   OWN_PATH     this workflow's path, .github/workflows/<file>
#   CANDIDATES   one line per tested-tree artifact the API returned:
#                "<name> <run id> <run head> <run event> <run conclusion> <run path> <expired>"
# Output: `duplicate=true` or `duplicate=false`, then a `reason:` line.
tested_tree_decide() {
  local name run head event conclusion path expired job tied="" taint runs common r
  if [ "${EVENT:-}" != push ]; then
    printf 'duplicate=false\nreason: a %s run is never a post-merge duplicate\n' "${EVENT:-unknown}"
    return 0
  fi
  case "${CATEGORY:-}" in
    "# category: test" | "# category: guard") ;;
    *)
      printf 'duplicate=false\nreason: only test and guard workflows skip; this one reads %s\n' "'${CATEGORY:-}'"
      return 0
      ;;
  esac
  if ! grep -qx 'opt-in' <<<"${SCAN:-}"; then
    printf 'duplicate=false\nreason: this workflow has not opted in (no "# tested-tree: merge-ref" line)\n'
    return 0
  fi
  tied="$(sed -n 's/^tied //p' <<<"${SCAN:-}")"
  if [ -z "$tied" ]; then
    printf 'duplicate=false\nreason: no job is tied to the answer\n'
    return 0
  fi
  taint="$(sed -n 's/^taint //p' <<<"${SCAN:-}")"
  taint="${taint%%$'\n'*}"
  if [ -n "$taint" ]; then
    printf 'duplicate=false\nreason: a tied job may run differently on a push: %s\n' "$taint"
    return 0
  fi
  if [ -z "${PUSH_TREE:-}" ] || [ -z "${OWN_PATH:-}" ]; then
    printf 'duplicate=false\nreason: the pushed tree or this workflow path is unread\n'
    return 0
  fi
  if [ -z "${MERGED_HEAD:-}" ]; then
    printf 'duplicate=false\nreason: no merged pull request explains this push\n'
    return 0
  fi
  # One run of the merged pull request must have recorded the pushed tree
  # for EVERY tied job; the runs that did, per job, are intersected.
  common=""
  for job in $tied; do
    runs=""
    while read -r name run head event conclusion path expired; do
      [ -n "${expired:-}" ] || continue
      # The tree and the job are compared here, not left to the API's filter.
      [ "$name" = "ceremony-tested-tree-$PUSH_TREE-$job" ] || continue
      [ "$head" = "$MERGED_HEAD" ] || continue
      [ "$event" = pull_request ] || continue
      [ "$conclusion" = success ] || continue
      [ "$path" = "$OWN_PATH" ] || continue
      [ "$expired" = false ] || continue
      runs+="$run"$'\n'
    done <<<"${CANDIDATES:-}"
    if [ "$job" = "$(head -n 1 <<<"$tied")" ]; then
      common="$runs"
    else
      common="$(grep -Fxf <(printf '%s' "$runs") <<<"$common" || true)"
    fi
    if [ -z "$(tr -d '\n' <<<"$common")" ]; then
      printf 'duplicate=false\nreason: no successful run of the merged pull request recorded tree %s for every tied job (first missing: %s)\n' "$PUSH_TREE" "$job"
      return 0
    fi
  done
  r="$(head -n 1 <<<"$common")"
  printf 'duplicate=true\nreason: the merged pull request'\''s run %s tested tree %s in every tied job\n' "$r" "$PUSH_TREE"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  tested_tree_decide
fi
