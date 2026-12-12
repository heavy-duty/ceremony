#!/usr/bin/env bash
# lib/settings.sh — the key=value settings .github/labels.conf may carry
# beside its panel, triage-actors and label rows (#652).
#
# The conf parsers send every line they do not recognise to the label-row
# parser, which refuses it and takes the whole board down. A setting is
# therefore named here once, and every parser that walks the conf skips a
# line this function accepts. Each setting has its own reader elsewhere;
# this file only says which lines are settings.

conf_setting_line() { # $1 = one conf line → 0 when it is a setting line
  case "$1" in
    version_file=* | maintainer=* | maintainer_merge=* | maintainer_merge_release=* | driver=* | planning=* | auto_merge=* | auto_merge_release=* | ci=*) return 0 ;;
  esac
  return 1
}
