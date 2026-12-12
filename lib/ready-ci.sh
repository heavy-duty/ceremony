#!/usr/bin/env bash
# lib/ready-ci.sh — under ci=ready, has CI actually run at this head since it
# was marked ready, and passed (#645)? Sourced by labels-reconcile and
# bin/ceremony-merge-gate; pure (jq over one GraphQL payload).
#
# Under ci=ready the check rollup can read green before CI has said anything.
# Right after a pull request is marked ready, the rollup holds the draft run's
# SKIPPED jobs beside the guards' SUCCESS, and lib/checks.sh counts SKIPPED as
# passing. A queued run has no start time and loses the newest-per-check
# collapse to those entries. Nothing else stands between that head and the
# merge: the fleet runs no branch protection, so the sweep's state and the
# merge gate are the gate. So under ci=ready the head is graded by its check
# suites, one per workflow file, the way crew's engine grades it:
#
#   - CI is the default branch's covered workflows: every file under
#     .github/workflows on the default branch with a `pull_request` trigger
#     whose first line is not `# category: housekeeping`, `release`, `build`
#     or `deploy`. Read from the default branch, never from the head, so a
#     pull request cannot drop its own CI from the count. Suites are keyed by
#     the run's workflow FILE, never by its `name:` (two files may share a
#     name, and a CI workflow may be named like the housekeeping caller).
#     Suites of other Actions workflows are not CI (the housekeeping caller is
#     a pull_request_target workflow and is never covered). Suites of other
#     apps (third-party CI) count, and so do commit statuses.
#   - Only suites created at or after the newest ready moment (the newest
#     ReadyForReviewEvent or ReopenedEvent) count: a green suite from an
#     earlier ready moment at the same head is that moment's word, not this
#     one's. A pull request opened ready has no such event, and every suite at
#     the head counts.
#   - A workflow's NEWEST suite is its word; in a same-second tie the worse
#     grade wins (red, then pending, then notrun, then green).
#   - A suite is red if its own conclusion is FAILURE, STARTUP_FAILURE,
#     TIMED_OUT or CANCELLED, or any run in it ended other than SUCCESS,
#     SKIPPED, NEUTRAL (or the holds below); pending if it has not completed,
#     if it or a run asks ACTION_REQUIRED or is STALE, if a run has not
#     completed, if it completed with no runs and no conclusion, or if it has
#     more runs than one page holds (unknown holds); notrun if every run was
#     SKIPPED or NEUTRAL, or it completed with no runs at all (nothing ran);
#     green otherwise. A suite with no workflow run and no check runs is an
#     app's empty placeholder and no evidence. More than a page of suites is
#     unknown, and holds.
#   - A status context is pending on PENDING or EXPECTED, green on SUCCESS,
#     red on anything else.
#
# The head's word, in that order: moved (the payload's head is not the head
# graded) | red | pending (including an unreadable default branch) | missing
# (a covered workflow reported nothing since ready) | notrun | green | none
# (the default branch has no covered workflow, and nothing else reported).
#
# notrun is never a pass and never expires: CI exists and has not run on this
# head. missing is never a pass either: a workflow the default branch runs on
# pull requests did not report — a dropped trigger, a paths or branches
# filter, or a run still to be created. It holds, and after the grace the
# caller warns; a paths-filtered workflow that legitimately skipped is held
# too (under-merging is the safe side; the builder or the maintainer reads
# the warning). none is the repository with no PR CI: ready_ci_word holds it
# as pending for a grace, READY_CI_GRACE_SECONDS (900) from the head's newest
# ready moment, then reads it as noci, which proceeds to the ordinary state
# derivation with a visible warning — crew's rule (crew#1018, the operator's
# ruling).
READY_CI_GRACE_SECONDS="${READY_CI_GRACE_SECONDS:-900}"

# The query the caller sends, with owner, name and number as variables.
# shellcheck disable=SC2016,SC2034 # GraphQL variables, not shell; read by the sourcing script
READY_CI_QUERY='query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    workflows: object(expression: "HEAD:.github/workflows") {
      ... on Tree { entries { path object { ... on Blob { text } } } }
    }
    pullRequest(number: $number) {
      createdAt headRefOid
      labels(first: 100) { nodes { name } }
      waivers: timelineItems(last: 50, itemTypes: [LABELED_EVENT]) {
        nodes { ... on LabeledEvent { createdAt actor { login } label { name } } } }
      timelineItems(last: 20, itemTypes: [READY_FOR_REVIEW_EVENT, REOPENED_EVENT]) {
        nodes { ... on ReadyForReviewEvent { createdAt } ... on ReopenedEvent { createdAt } } }
      commits(last: 1) { nodes { commit {
        oid
        checkSuites(last: 100) { totalCount nodes {
          status conclusion createdAt app { slug }
          workflowRun { event file { path } workflow { name resourcePath } }
          checkRuns(first: 100, filterBy: {checkType: LATEST}) { totalCount nodes { status conclusion } }
        } }
        status { contexts { state } }
      } } }
    }
  } }'

ready_ci_grade() { # $1 = the head graded; payload on stdin → moved|red|pending|missing|notrun|green|none
  jq -r --arg head "$1" --argjson skew "${READY_CI_SKEW_SECONDS:-60}" '
    def red_conclusion: . as $k | ["FAILURE", "STARTUP_FAILURE", "TIMED_OUT", "CANCELLED"] | index($k) != null;
    def hold_conclusion: . as $k | ["ACTION_REQUIRED", "STALE"] | index($k) != null;
    def pass_conclusion: . as $k | ["SUCCESS", "SKIPPED", "NEUTRAL"] | index($k) != null;
    def run_grade:
      (.conclusion // "") as $k
      | if .status != "COMPLETED" or $k == "" or ($k | hold_conclusion) then "pending"
        elif ($k | pass_conclusion) then (if $k == "SUCCESS" then "green" else "notrun" end)
        else "red" end;
    def suite_grade:
      (.conclusion // "") as $k
      | [.checkRuns.nodes[]? | run_grade] as $runs
      | ((.checkRuns.totalCount // 0) > ($runs | length)) as $truncated
      | if ($k | red_conclusion) or ($runs | index("red")) != null then "red"
        elif .status != "COMPLETED" or $truncated or ($k | hold_conclusion)
             or ($runs | index("pending")) != null then "pending"
        elif ($runs | length) == 0 then (if ($k | pass_conclusion) then "notrun" else "pending" end)
        elif ($runs | index("green")) != null then "green"
        else "notrun" end;
    def rank: {"red": 4, "pending": 3, "notrun": 2, "green": 1}[.];
    def status_grade:
      (.state // "") as $st
      | if $st == "PENDING" or $st == "EXPECTED" then "pending"
        elif $st == "SUCCESS" then "green"
        else "red" end;
    def epoch: try (sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) catch null;
    def first_line: (split("\n") | map(select(test("^\\s*$") | not)) | first // "");
    def category: first_line | (capture("^#\\s*category:\\s*(?<c>[a-z]+)\\s*$").c // "");
    # The trigger names of the `on:` key: its inline value and the lines
    # indented under it, comments dropped, every word kept. Block, list and
    # flow forms, quoted or not, all reduce to the same words.
    def triggers:
      split("\n") | map(sub("\r$"; ""))
      | (map(test("^(on|\"on\"|\u0027on\u0027|true)\\s*:")) | index(true)) as $i
      | if $i == null then []
        else .[$i:] as $rest
             | ([$rest[1:][] | test("^[^\\s#]")] | index(true)) as $end
             | ($rest[0:(if $end == null then ($rest | length) else $end + 1 end)])
             | map(sub("(^|\\s)#.*$"; "") | sub("^(on|\"on\"|\u0027on\u0027|true)\\s*:"; ""))
             | join(" ") | [splits("[^A-Za-z0-9_]+")] | map(select(. != ""))
        end;
    def pr_trigger: triggers | (index("pull_request") != null or index("pull_request_target") != null);
    .data.repository as $repo
    | ($repo.pullRequest // {}) as $pr
    | ($pr.commits.nodes[0].commit // {}) as $c
    | if ($pr.headRefOid // "") != $head then "moved"
      elif ($c.oid // "") != $head then "pending"
      else
        ($repo.workflows.entries | if type == "array" then [.[] | select((.path // "") | test("\\.ya?ml$"))] else null end) as $files
        # Workflow files whose text was not read: unknown, which holds.
        | ($files // [] | map(select((.object.text | type) != "string")) | length > 0) as $unread
        | ($files // [] | map(select((.object.text | type) == "string") | {path, category: (.object.text | category), pr: (.object.text | pr_trigger)})) as $wfs
        | ($wfs | map(select(.category == "housekeeping") | .path)) as $housekeeping
        # Covered: must report. Release, build, deploy and housekeeping never are.
        | (if $files == null then null else
             $wfs | map(select(.pr and ((.category as $k | ["housekeeping", "release", "build", "deploy"] | index($k)) == null)) | .path)
           end) as $covered
        # The lower bound: the newest ready moment, or the opening, less a skew.
        | (([$pr.timelineItems.nodes[]?.createdAt // empty] | max) // $pr.createdAt // null) as $since_iso
        | (if $since_iso == null then null else (($since_iso | epoch) // null) end) as $since
        | ($c.checkSuites // {}) as $cs
        | [ $cs.nodes[]?
            | (.workflowRun.file.path
               // (.workflowRun.workflow.resourcePath // "" | if . == "" then null
                   else ".github/workflows/" + (split("/") | last) end)) as $file
            | ((.app.slug // "") == "github-actions") as $actions
            | select($file != null or (.checkRuns.totalCount // 0) > 0)
            | select($file == null or ($housekeeping | index($file)) == null)
            # The ready-moment bound applies to Actions suites only.
            | select(($actions | not) or ($since != null and ((.createdAt // "" | epoch) // 0) >= $since - $skew))
            | {file: $file, actions: $actions, app: (.app.slug // "?"), event: (.workflowRun.event // ""),
               at: (.createdAt // ""), grade: suite_grade} ] as $suites
        # A workflow file: per event, its newest suite (a same-second tie
        # takes the worse); red or pending in either event wins, else the
        # newest word.
        | ($suites | map(select(.file != null)) | group_by(.file)
           | map({file: .[0].file,
                  groups: (group_by(.event) | map(max_by([.at, (.grade | rank)])))}
                 | .grade = ([.groups[].grade] as $g
                   | if ($g | index("red")) != null then "red"
                     elif ($g | index("pending")) != null then "pending"
                     else (.groups | max_by([.at, (.grade | rank)]) | .grade) end))) as $byfile
        | ($byfile | map(select(.file as $f | ($covered // []) | index($f) != null))) as $coveredfiles
        | ($byfile | map(select(.file as $f | ($covered // []) | index($f) == null))) as $otherfiles
        # Other apps: the newest suite per app is its word (red anywhere was taken above).
        | ($suites | map(select(.file == null)) | group_by(.app) | map(max_by([.at, (.grade | rank)]))) as $apps
        | ([($c.status // {}).contexts[]? | status_grade]) as $statuses
        | (($coveredfiles | map(.grade)) + ($apps | map(.grade)) + $statuses
           + ($otherfiles | map(.grade) | map(select(. == "red" or . == "pending")))) as $g
        | ($coveredfiles | map(.file)) as $reported
        | [($covered // [])[] | . as $p | select(($reported | index($p)) == null)] as $missing
        | (($cs.totalCount // 0) > ($cs.nodes // [] | length)) as $truncated
        # Red from any workflow file, covered or not, in either event, and
        # from any other app suite at the head, is red.
        | (($byfile | map(.grade) | index("red")) != null
           or ($suites | map(select(.file == null and .grade == "red")) | length) > 0) as $anyred
        | if $anyred or ($g | index("red")) != null then "red"
          elif $covered == null or $unread or $since == null then "pending"
          elif ($g | index("pending")) != null then "pending"
          elif ($missing | length) > 0 then (if $truncated then "pending" else "missing" end)
          elif ($g | index("notrun")) != null then "notrun"
          elif ($g | index("green")) != null then "green"
          else "none" end
      end'
}

# ready_ci_since — payload on stdin → epoch of the newest ready moment, else
# of the pull request's opening; nothing when neither reads.
ready_ci_since() {
  jq -r '.data.repository.pullRequest
      | ([.timelineItems.nodes[]?.createdAt // empty] | max) // .createdAt // empty
      | if . == null or . == "" then empty else fromdateiso8601 end' 2>/dev/null || true
}

# The way out of a covered workflow that never reports (a paths or branches
# filter, a trigger the head's copy dropped): a maintainer labels the pull
# request ci:waived after its newest ready moment. It waives a missing
# workflow and nothing else — red, pending and all-skipped still refuse — and
# it lapses with the ready moment: a push returns the pull request to draft,
# and marking it ready asks again.
READY_CI_WAIVER_LABEL="ci:waived"

# ready_ci_waivers CONF → the maintainer= logins, one line; empty when none
# or the line is unreadable (no waiver is the safe side).
ready_ci_waivers() {
  local line value="" seen=false login out=""
  [ -f "$1" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      maintainer=*)
        [ "$seen" = false ] || return 0
        seen=true value="${line#maintainer=}" ;;
    esac
  done <"$1"
  for login in $value; do
    case "$login" in *[!A-Za-z0-9-]*) return 0 ;; esac
    out+="$login "
  done
  printf '%s\n' "${out% }"
}

# ready_ci_waived MAINTAINERS — payload on stdin → rc 0 when the pull request
# carries ci:waived and its newest application, by a maintainer, is no older
# than the newest ready moment.
ready_ci_waived() {
  [ -n "$1" ] || return 1
  jq -e --arg who "$1" --arg label "$READY_CI_WAIVER_LABEL" '
    .data.repository.pullRequest as $pr
    | ($who | split(" ") | map(select(. != ""))) as $maintainers
    | (([$pr.timelineItems.nodes[]?.createdAt // empty] | max) // $pr.createdAt // "") as $since
    | ([$pr.labels.nodes[]?.name] | any(. == $label)) as $carried
    | ([$pr.waivers.nodes[]? | select(.label.name == $label)] | sort_by(.createdAt) | last) as $last
    | $carried and $last != null and $since != ""
      and ([$maintainers[] | select(. == ($last.actor.login // ""))] | length > 0)
      and (($last.createdAt // "") >= $since)' >/dev/null 2>&1
}

# ready_ci_word HEAD NOW — payload on stdin → green|red|pending|notrun|missing|
# missing-late|noci|moved. none becomes pending inside the grace and noci
# after it; missing becomes missing-late after it (still a hold: the caller
# warns). A ready moment that cannot be read never starts the grace's clock,
# so it holds. An unreadable or unparseable payload is pending. A missing
# workflow a maintainer waived (READY_CI_MAINTAINERS, ready_ci_waived) is
# waived, which proceeds with a warning.
ready_ci_word() {
  local payload grade since late=""
  payload="$(cat)"
  grade="$(ready_ci_grade "$1" <<<"$payload" 2>/dev/null)" || grade=pending
  grade="${grade:-pending}"
  case "$grade" in
    none | missing) ;;
    *) printf '%s\n' "$grade"; return 0 ;;
  esac
  since="$(ready_ci_since <<<"$payload")"
  if [ -n "$since" ] && [ $(($2 - since)) -ge "$READY_CI_GRACE_SECONDS" ]; then
    late=yes
  fi
  if [ "$grade" = missing ] && ready_ci_waived "${READY_CI_MAINTAINERS:-}" <<<"$payload"; then
    echo waived
    return 0
  fi
  case "$grade:$late" in
    none:yes) echo noci ;;
    none:) echo pending ;;
    missing:yes) echo missing-late ;;
    missing:) echo missing ;;
  esac
}

# ready_ci_mergeable WORD — the one predicate both gates ask.
ready_ci_mergeable() { [ "$1" = green ] || [ "$1" = noci ] || [ "$1" = waived ]; }
