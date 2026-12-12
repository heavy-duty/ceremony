#!/usr/bin/env bash
# lib/merge-gate.sh — the maintainer merge gate, pure (#652).
#
# Sourced, never executed. The operator merges every pull request by
# default; the maintainer's verdict is advice. Two independent settings in
# .github/labels.conf hand the press to the maintainer: maintainer_merge for
# ordinary pull requests and maintainer_merge_release for release pull
# requests (those carrying the `release` label — the same selector the
# sweep's auto_merge and auto_merge_release use). Each is off by default.
#
# Ceremony states the gate; the driver presses. Crew's engine asks this gate
# when the maintainer's merge-approved message arrives and merges only on
# MERGE, with the method the dial names. A human maintainer in a repository
# crew does not drive reads the same gate as doctrine (MAINTAINER.md).

# shellcheck source=lib/conf-setting.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/conf-setting.sh"

MAINTAINERS=()
MAINTAINER_MERGE=off
MAINTAINER_MERGE_RELEASE=off

conf_merge_settings() { # $1 = conf → MAINTAINERS, MAINTAINER_MERGE, MAINTAINER_MERGE_RELEASE
  # Each dial takes the sweep's auto_merge closed set — off, or the merge
  # method to press — and is off when absent.
  local conf="$1" value login key
  local -a row=()
  MAINTAINERS=()
  value="$(conf_setting "$conf" maintainer)" || return
  read -r -a row <<<"$value"
  for login in ${row[@]+"${row[@]}"}; do
    case "$login" in
      *[!A-Za-z0-9-]*)
        echo "settings: malformed maintainer login '$login' in $conf" >&2
        return 1
        ;;
    esac
    MAINTAINERS+=("$login")
  done
  for key in maintainer_merge maintainer_merge_release; do
    value="$(conf_setting "$conf" "$key")" || return
    value="${value:-off}"
    case "$value" in
      off | merge | squash | rebase) ;;
      *)
        echo "settings: $key must be one of: off, merge, squash, rebase (got '$value') in $conf" >&2
        return 1
        ;;
    esac
    if [ "$key" = maintainer_merge ]; then
      MAINTAINER_MERGE="$value"
    else
      MAINTAINER_MERGE_RELEASE="$value"
    fi
  done
  # A dial with nobody to turn it is a conf error, not an open gate.
  if [ "${#MAINTAINERS[@]}" -eq 0 ] &&
    { [ "$MAINTAINER_MERGE" != off ] || [ "$MAINTAINER_MERGE_RELEASE" != off ]; }; then
    echo "settings: maintainer_merge or maintainer_merge_release is on but no maintainer= line names the maintainer in $conf" >&2
    return 1
  fi
}

is_maintainer() { # $1 = login
  local m
  for m in ${MAINTAINERS[@]+"${MAINTAINERS[@]}"}; do
    [ "$m" = "$1" ] && return 0
  done
  return 1
}

merge_gate_decide() { # facts in env → stdout "MERGE|REFUSE<TAB>setting<TAB>method<TAB>reason"
  # SENDER     the login the merge-approved came from (the driver's fact:
  #            the box it read the message from, never a field of it)
  # LABELS     the pull request's label names, one per line
  # PR_STATE   open | closed
  # DRAFT      true | false
  # HEAD_SHA   the pull request's head now
  # APPROVED_SHA  the head the maintainer judged; required — empty refuses
  # CI_AT_HEAD    "pass", or why CI at HEAD_SHA is not mergeable; the
  #            command grades it at the head it answers for (#645). The
  #            label says what the sweep saw; this says what is true now,
  #            and nothing else stands between the press and the merge.
  #            Unset refuses: an ungraded head is not a mergeable one.
  # The order is the order a reader asks: who, may they, is it still the
  # thing they judged.
  local setting method
  if grep -qxF release <<<"${LABELS-}"; then
    setting=maintainer_merge_release method="$MAINTAINER_MERGE_RELEASE"
  else
    setting=maintainer_merge method="$MAINTAINER_MERGE"
  fi
  refuse() { printf 'REFUSE\t%s\t%s\t%s\n' "$setting" "$method" "$1"; }
  if ! is_maintainer "${SENDER-}"; then
    refuse "${SENDER:-(nobody)} is not this repository's maintainer (maintainer= in .github/labels.conf names ${MAINTAINERS[*]:-nobody})"
  elif [ "$method" = off ]; then
    refuse "$setting is off: the operator merges this pull request; the maintainer's verdict is advice"
  elif [ "${PR_STATE-}" != open ]; then
    refuse "the pull request is ${PR_STATE:-unknown}, not open"
  elif [ "${DRAFT-}" != false ]; then
    refuse "the pull request is a draft"
  elif ! grep -qxF state:needs-human <<<"${LABELS-}"; then
    refuse "the pull request is not at state:needs-human: the panel has not converged"
  elif [ -z "${APPROVED_SHA-}" ]; then
    refuse "the merge-approved names no head: an approval must say which head it judged"
  elif [ "$APPROVED_SHA" != "${HEAD_SHA-}" ]; then
    refuse "the maintainer approved $APPROVED_SHA but the head is now ${HEAD_SHA:-unknown}: judge the new head"
  elif [ "${CI_AT_HEAD-}" != pass ]; then
    refuse "CI at ${HEAD_SHA:-the head} is not mergeable: ${CI_AT_HEAD:-it was not graded}"
  else
    printf 'MERGE\t%s\t%s\t%s\n' "$setting" "$method" "merge-approved by ${SENDER} under $setting=$method"
  fi
}
