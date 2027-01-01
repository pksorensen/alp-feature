#!/usr/bin/env bash
# Station «Opdater»: et kodetrin (`trigger.run`), ingen LLM. Kortet er her lige efter at et
# menneske har godkendt PR'et, eller efter at «Konflikt» har løst en konflikt. Scriptet
# bringer DETTE korts PR på højde med standardgrenen, før «Afslut» merger det:
#
#   mergebart, eller opdateret uden konflikt       → exit 0  («Afslut»)
#   konflikt med standardgrenen                    → exit 1  («Konflikt», en agent løser den)
#   alt andet (lukket, merget, udkast, intet PR,
#   opsætningsfejl)                                → exit 0  («Afslut» afgør og siger hvorfor)
#
# Kun en ægte konflikt giver exit 1. Alt andet går videre til «Afslut», som allerede har
# de rigtige udfald for det, så kortet ikke sendes til en agent for noget et menneske skal
# afgøre. PR'et findes som i finish.sh: præcis kortets gren i projektets eget repo, og
# præcis kortets markør i beskrivelsen.
#
# Miljø: BRANCH_PREFIX (standard alp/feature-), LINE_SLUG (standard alp-feature).
set -uo pipefail

BRANCH_PREFIX="${BRANCH_PREFIX:-alp/feature-}"
LINE_SLUG="${LINE_SLUG:-alp-feature}"

out() { echo "$*"; }
pass() { out "UDFALD: videre — $* «Afslut» afgør kortet."; exit 0; }
conflict() { out "UDFALD: konflikt — $*"; exit 1; }

CARD="${AGENTICS_TASK_ID:-}"
[ -n "$CARD" ] || pass "runneren gav ikke kortets id (AGENTICS_TASK_ID)."
[[ "$CARD" =~ ^[A-Za-z0-9_-][A-Za-z0-9._-]{0,199}$ ]] || pass "AGENTICS_TASK_ID har en form linjen ikke kender."
BRANCH="${BRANCH_PREFIX}${CARD:0:8}"
MARKER="<!-- ${LINE_SLUG} kort:${CARD} -->"

# shellcheck source=gh-env.sh
source "$(dirname "${BASH_SOURCE[0]}")/gh-env.sh" || pass "gh kunne ikke sættes op."
command -v jq >/dev/null 2>&1 || pass "jq mangler i devcontaineren."

REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null)" || pass "kunne ikke slå projektets repo op."
[ -n "$REPO" ] || pass "kunne ikke slå projektets repo op."
out "Repo: $REPO"
out "Kort: $CARD"
out "Gren: $BRANCH"

FIELDS="number,url,state,headRefName,isCrossRepository,body,createdAt,mergeable,mergeStateStatus"
raw="$(gh pr list --repo "$REPO" --state open --head "$BRANCH" --limit 50 --json "$FIELDS" 2>/dev/null)" || pass "gh pr list fejlede."
ours="$(jq --arg b "$BRANCH" --arg m "$MARKER" '[.[] | select(.headRefName == $b and .isCrossRepository == false
    and ((.body // "") | contains($m)))]' <<<"$raw")"
[ "$(jq 'length' <<<"$ours")" -eq 1 ] || pass "der er ikke præcis ét åbent PR for kortet."
num="$(jq -r '.[0].number' <<<"$ours")"
url="$(jq -r '.[0].url' <<<"$ours")"
out "PR: #$num"

state() { gh pr view "$num" --repo "$REPO" --json mergeable,mergeStateStatus 2>/dev/null; }

# GitHub regner `mergeable` ud i baggrunden; UNKNOWN betyder «ikke færdig endnu».
read_state() {
  local i s
  for i in 1 2 3 4 5 6 7 8 9 10; do
    s="$(state)" || s='{}'
    mergeable="$(jq -r '.mergeable // "UNKNOWN"' <<<"$s")"
    merge_state="$(jq -r '.mergeStateStatus // "UNKNOWN"' <<<"$s")"
    [ "$mergeable" != "UNKNOWN" ] && return 0
    sleep 6
  done
}

read_state
out "mergeable=$mergeable mergeStateStatus=$merge_state"
[ "$mergeable" = "CONFLICTING" ] && conflict "PR'et kan ikke merges uden at løse konflikter med standardgrenen · $url"

if [ "$merge_state" = "BEHIND" ]; then
  out "Grenen er bagud — opdaterer den fra standardgrenen …"
  gh pr update-branch "$num" --repo "$REPO" >/dev/null 2>&1 \
    || conflict "grenen kunne ikke opdateres automatisk fra standardgrenen · $url"
  sleep 10
  read_state
  out "mergeable=$mergeable mergeStateStatus=$merge_state"
  [ "$mergeable" = "CONFLICTING" ] && conflict "PR'et kan ikke merges uden at løse konflikter med standardgrenen · $url"
fi

out "UDFALD: opdateret — PR'et er på højde med standardgrenen uden konflikter · $url"
exit 0
