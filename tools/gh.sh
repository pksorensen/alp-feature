#!/usr/bin/env bash
# `gh` med token fra runnerens socket. Til agentstationerne, hvis miljø ikke overlever
# fra det ene Bash-kald til det næste:
#
#   bash /tmp/alp-feature/tools/gh.sh pr list --state open
source "$(dirname "${BASH_SOURCE[0]}")/gh-env.sh" || exit 2
exec gh "$@"
