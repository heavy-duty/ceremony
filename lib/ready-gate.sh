#!/usr/bin/env bash
# lib/ready-gate.sh — CI on ready (#645): which pull request goes back to
# draft, and when. Pure: no git, no gh, no network. actions/ready-gate gathers
# the facts and performs the conversion; labels-reconcile asks the round-close
# question with its own state machine and reads only conf_ci from here.
#
# The rule the three conversions keep: CI ran on exactly the head that is
# being reviewed. A repository opts in with `ci=ready` in .github/labels.conf
# (no line means `ci=push`, CI on every push, which is every repository's
# behaviour before this tag). Under `ci=ready` the test and guard workflows
# run when a pull request is opened ready, reopened, or marked ready, and
# never on a push; so a push to a ready pull request would leave it ready
# over a head no CI ran on. That push returns it to draft, and so does a red
# run on the ready head, and so does a review round that closes without full
# approval. Converting a draft is a no-op, so this and any other engine that
# converts (crew's builder does, at round close) are safe in either order.
#
# Sourced for its functions; executed as `ready-gate.sh decide push|red` by
# actions/ready-gate with the facts in the environment.

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -euo pipefail
else
  set -u
fi

# conf_ci FILE → ready | push (no line: push). A second line, or a value
# outside the closed set, is refused rather than read: a typo that silently
# meant `push` would leave a repository converting nothing while its CI no
# longer runs on a push, which is exactly the stale-green state this prevents.
conf_ci() {
  local conf="$1" line value="" seen=false
  [ -f "$conf" ] || {
    echo "ready-gate: missing config: $conf" >&2
    return 2
  }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      ci=*)
        [ "$seen" = false ] || {
          echo "ready-gate: duplicate ci= line in $conf" >&2
          return 2
        }
        seen=true
        value="${line#ci=}"
        ;;
    esac
  done <"$conf"
  [ "$seen" = true ] || {
    echo push
    return 0
  }
  case "$value" in
    ready | push) printf '%s\n' "$value" ;;
    *)
      echo "ready-gate: ci=$value in $conf is not one of: ready push" >&2
      return 2
      ;;
  esac
}

# The run conclusions that count as red. `cancelled` is not one: a run a newer
# ready moment displaced is cancelled, and that newer run is the verdict.
# `action_required` waits on a person, and `neutral` and `skipped` are not
# failures. The workflow overlay pre-filters on the same set; a test holds the
# two lists together.
RED_CONCLUSIONS="failure timed_out startup_failure"

ready_gate_is_red() { # $1 = conclusion → 0 when it counts as red
  case " $RED_CONCLUSIONS " in
    *" $1 "*) return 0 ;;
  esac
  return 1
}

_epoch_or_empty() { # $1 = a number of seconds or empty → it, or rc 1 when neither
  case "$1" in
    "") return 0 ;;
    *[!0-9]*) return 1 ;;
  esac
  return 0
}

# ready_gate_push — a push landed on a pull request. Facts, from the caller:
#   CI_MODE     ready | push
#   PR_STATE    OPEN | CLOSED | MERGED (as GraphQL spells it)
#   PR_DRAFT    true | false, read now, not from the event
#   PR_HEAD     the head now
#   EVENT_HEAD  the head the push produced
#   PUSHED_AT   epoch seconds of the push (the event's updated_at); may be empty
#   READY_AT    epoch seconds of the newest ReadyForReviewEvent; empty if none
# Output: `convert` or `keep: <why>` on stdout; exit 2 on a missing fact.
ready_gate_push() {
  local f
  for f in CI_MODE PR_STATE PR_DRAFT PR_HEAD EVENT_HEAD; do
    [ -n "${!f:-}" ] || {
      echo "ready-gate: $f is empty — refusing to decide" >&2
      return 2
    }
  done
  if ! _epoch_or_empty "${PUSHED_AT:-}" || ! _epoch_or_empty "${READY_AT:-}"; then
    echo "ready-gate: PUSHED_AT or READY_AT is not epoch seconds — refusing to decide" >&2
    return 2
  fi
  if [ "$CI_MODE" != ready ]; then
    echo "keep: ci=$CI_MODE — CI runs on every push here, so a push needs no conversion"
    return 0
  fi
  if [ "$PR_STATE" != OPEN ]; then
    echo "keep: the pull request is $PR_STATE"
    return 0
  fi
  if [ "$PR_DRAFT" = true ]; then
    echo "keep: already a draft"
    return 0
  fi
  # A later push has its own event, and that event's run answers for it; the
  # concurrency group cancels this run once that one starts. Converting here
  # would act on a head this event never saw.
  if [ "$PR_HEAD" != "$EVENT_HEAD" ]; then
    echo "keep: the head moved on to $PR_HEAD; that push's own run decides"
    return 0
  fi
  # The builder marked the pull request ready again after this push, and that
  # ready moment started CI on this head. Strictly after: in the same second
  # the order is unknown, and an unknown order converts, because a spurious
  # draft costs one mark-ready while a missed one leaves a ready pull request
  # over a head no CI ran on.
  if [ -n "${READY_AT:-}" ] && [ -n "${PUSHED_AT:-}" ] && [ "$READY_AT" -gt "$PUSHED_AT" ]; then
    echo "keep: marked ready after this push, so CI ran on this head"
    return 0
  fi
  echo convert
}

# ready_gate_red — a test or guard run completed. Facts, from the caller:
#   CI_MODE         ready | push
#   RUN_EVENT       the event that started the run
#   RUN_CONCLUSION  its conclusion
#   RUN_HEAD        the head commit it ran for
#   RUN_STARTED_AT  epoch seconds the run (this attempt) started; may be empty
#   PR_NUMBER       the open pull request at RUN_HEAD; empty when none
#   PR_DRAFT, PR_HEAD, READY_AT — as for ready_gate_push, read now
# Output: `convert` or `keep: <why>`; exit 2 on a missing fact.
ready_gate_red() {
  local f
  for f in CI_MODE RUN_EVENT RUN_CONCLUSION RUN_HEAD; do
    [ -n "${!f:-}" ] || {
      echo "ready-gate: $f is empty — refusing to decide" >&2
      return 2
    }
  done
  if ! _epoch_or_empty "${RUN_STARTED_AT:-}" || ! _epoch_or_empty "${READY_AT:-}"; then
    echo "ready-gate: RUN_STARTED_AT or READY_AT is not epoch seconds — refusing to decide" >&2
    return 2
  fi
  if [ "$CI_MODE" != ready ]; then
    echo "keep: ci=$CI_MODE — a red run here is the builder's to answer, not a draft"
    return 0
  fi
  if [ "$RUN_EVENT" != pull_request ]; then
    echo "keep: a $RUN_EVENT run belongs to no pull request"
    return 0
  fi
  if ! ready_gate_is_red "$RUN_CONCLUSION"; then
    echo "keep: the run concluded $RUN_CONCLUSION"
    return 0
  fi
  if [ -z "${PR_NUMBER:-}" ]; then
    echo "keep: no open pull request has $RUN_HEAD as its head"
    return 0
  fi
  for f in PR_DRAFT PR_HEAD; do
    [ -n "${!f:-}" ] || {
      echo "ready-gate: $f is empty — refusing to decide" >&2
      return 2
    }
  done
  if [ "$PR_DRAFT" = true ]; then
    echo "keep: already a draft"
    return 0
  fi
  # The verdict is of a head, and the pull request has moved past it: the
  # newer head is either a draft already (the push converted it) or ready
  # with its own run, which answers for it.
  if [ "$PR_HEAD" != "$RUN_HEAD" ]; then
    echo "keep: the head moved on to $PR_HEAD"
    return 0
  fi
  # A run from before the newest ready moment is not that moment's verdict:
  # the ready moment started a run of its own, and the per-PR concurrency group
  # cancelled this one or will be answered by that one. The same second reads
  # as fresh, because the run a ready moment starts begins within it.
  if [ -n "${READY_AT:-}" ] && [ -n "${RUN_STARTED_AT:-}" ] && [ "$RUN_STARTED_AT" -lt "$READY_AT" ]; then
    echo "keep: this run started before the newest ready moment"
    return 0
  fi
  echo convert
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1:-} ${2:-}" in
    "decide push") ready_gate_push ;;
    "decide red") ready_gate_red ;;
    *)
      echo "usage: ready-gate.sh decide push|red   (facts in the environment)" >&2
      exit 2
      ;;
  esac
fi
