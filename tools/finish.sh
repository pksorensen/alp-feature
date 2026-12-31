#!/usr/bin/env bash
# Station «Afslut»: et kodetrin (`trigger.run`), ingen LLM. Kortet er her fordi et
# menneske godkendte porten «Funktion godkendt». Scriptet finder DETTE korts feature-PR i
# projektets repo og afgør kortet på GitHubs tilstand — ikke på et jobs status:
#
#   merget allerede                      → exit 0  (Færdig)
#   åbent, ingen røde checks, mergebart  → squash-merge, læs tilstanden igen,
#                                          exit 0 kun hvis GitHub siger MERGED
#   lukket uden merge, konflikt, røde
#   checks, ændringer ønsket, udkast     → exit 1  (Stoppet)
#   kunne ikke afgøres                   → exit 2  (Stoppet)
#
# Der kan være flere feature-PR'er åbne på én gang, ét pr. kort. Derfor findes PR'et på
# kortets id, ikke på «det nyeste med præfikset»:
#
#   - grenen er præcis `alp/feature-<de første 8 tegn af kort-id'et>` (sat af «Byg»),
#   - grenen ligger i projektets eget repo (ikke en fork),
#   - beskrivelsen bærer præcis `<!-- alp-feature kort:<hele kort-id'et> -->`.
#
# Kort-id'et kommer fra AGENTICS_TASK_ID, som runneren eksporterer til kodetrin fra
# pks 7.52.0 (pks-cli AgenticsRunnerRunCommand.CodeStep.cs, BuildCodeStepIdentityExportLines).
# Mangler den, stopper scriptet — det gætter aldrig.
#
# DRY_RUN=1 gør alt undtagen selve `gh pr merge` — til at prøve scriptet mod et repo.
#
# Runneren sender kun en `exit N`-linje og de SIDSTE ~2000 tegn af outputtet til kortet
# (pks-cli CodeStepLogsMaxChars), så resuméet og linjen `UDFALD: …` skrives TIL SIDST.
set -uo pipefail

BRANCH_PREFIX="${BRANCH_PREFIX:-alp/feature-}"
WAIT_MINUTES="${WAIT_MINUTES:-100}"
RELEASE_LABEL="${RELEASE_LABEL:-}"   # tom = ingen label; kun til repoer hvis merge-krav venter på en
NO_CHECKS_GRACE_SECONDS="${NO_CHECKS_GRACE_SECONDS:-180}"
DRY_RUN="${DRY_RUN:-0}"

out() { echo "$*"; }
fail_setup() { out "UDFALD: fejl — $*"; exit 2; }

CARD="${AGENTICS_TASK_ID:-}"
[ -n "$CARD" ] || fail_setup "runneren gav ikke kortets id (AGENTICS_TASK_ID mangler — kræver pks ≥ 7.52.0 på runneren). Opdatér runneren og kør «Afslut» igen, eller merg PR'et på GitHub og flyt kortet."
# Runneren afviser selv id'er med andre tegn; tjekket her holder også hvis den ikke gør.
[[ "$CARD" =~ ^[A-Za-z0-9_-][A-Za-z0-9._-]{0,199}$ ]] || fail_setup "AGENTICS_TASK_ID har en form linjen ikke kender"
BRANCH="${BRANCH_PREFIX}${CARD:0:8}"
MARKER="<!-- alp-feature kort:${CARD} -->"

# shellcheck source=gh-env.sh
source "$(dirname "${BASH_SOURCE[0]}")/gh-env.sh" || fail_setup "gh kunne ikke sættes op"
command -v jq >/dev/null 2>&1 || fail_setup "jq mangler i devcontaineren"

REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null)" \
  || fail_setup "kunne ikke slå projektets repo op med gh (står stationen i en checkout med origin på GitHub?)"
[ -n "$REPO" ] || fail_setup "kunne ikke slå projektets repo op"
out "Repo: $REPO"
out "Kort: $CARD"
out "Gren: $BRANCH"

FIELDS="number,url,title,state,headRefName,headRefOid,isCrossRepository,body,createdAt,isDraft,mergeable,mergeStateStatus,reviewDecision"
VIEW_FIELDS="$FIELDS,statusCheckRollup"

# PR'er fra præcis kortets gren i projektets EGET repo. Et fork-PR kan bære et hvilket
# som helst grennavn og en hvilken som helst beskrivelse, så det tæller aldrig.
on_branch() {
  jq --arg b "$BRANCH" '[.[] | select(.headRefName == $b and .isCrossRepository == false)]'
}

# `--head` filtrerer på grennavnet; jq-filteret ovenfor holder også hvis gh's filter
# skulle være løsere. Giver det ingenting, de seneste 200 som reserve.
raw="$(gh pr list --repo "$REPO" --state all --head "$BRANCH" --limit 50 --json "$FIELDS" 2>/dev/null)" \
  || fail_setup "gh pr list fejlede"
prs="$(on_branch <<<"$raw")"
if [ "$(jq 'length' <<<"$prs")" -eq 0 ]; then
  raw="$(gh pr list --repo "$REPO" --state all --limit 200 --json "$FIELDS" 2>/dev/null)" \
    || fail_setup "gh pr list fejlede"
  prs="$(on_branch <<<"$raw")"
fi

# Et ÅBENT PR fra kortets gren uden præcis dette korts markør: «Byg» glemte markøren,
# eller et andet kort har samme 8 første tegn (id'ets første 8 tegn er et tidsstempel i
# millisekunder). Begge dele afgør et menneske — linjen merger ikke noget den ikke kan
# knytte til kortet.
foreign_open="$(jq -r --arg m "$MARKER" '[.[] | select(.state == "OPEN"
    and (((.body // "") | contains($m)) | not))] | map(.url) | join(" ")' <<<"$prs")"
if [ -n "$foreign_open" ]; then
  out "UDFALD: fejl — åbent PR fra $BRANCH uden dette korts markør: $foreign_open. Merg eller luk det på GitHub, og flyt kortet."
  exit 2
fi

ours="$(jq --arg m "$MARKER" '[.[] | select((.body // "") | contains($m))]' <<<"$prs")"
open_count="$(jq '[.[] | select(.state == "OPEN")] | length' <<<"$ours")"
if [ "$open_count" -gt 1 ]; then
  jq -r '.[] | select(.state == "OPEN") | "  - #\(.number) \(.url)"' <<<"$ours"
  out "UDFALD: fejl — $open_count åbne PR'er for kortet; linjen ved ikke hvilket der er godkendt. Luk de forkerte på GitHub og kør «Afslut» igen."
  exit 2
fi
# Åbent før merget før lukket; inden for hver tilstand det nyeste.
pr="$(jq '[.[] | . + {rank: ({"OPEN": 0, "MERGED": 1, "CLOSED": 2}[.state] // 3)}]
          | sort_by(.rank, (.createdAt | fromdateiso8601 | -.)) | .[0] // empty | del(.rank)' <<<"$ours")"
[ -n "$pr" ] || { out "UDFALD: fejl — intet PR fra $BRANCH med kortets markør i $REPO"; exit 2; }

num="$(jq -r .number <<<"$pr")"
url="$(jq -r .url <<<"$pr")"
out "PR: #$num $(jq -r .title <<<"$pr")"

view() { gh pr view "$num" --repo "$REPO" --json "$VIEW_FIELDS" 2>/dev/null; }

case "$(jq -r .state <<<"$pr")" in
  MERGED) out "UDFALD: merget — allerede merget på GitHub · $url"; exit 0 ;;
  CLOSED) out "UDFALD: lukket — PR'et blev lukket uden merge · $url"; exit 1 ;;
esac

[ "$(jq -r .isDraft <<<"$pr")" = "true" ] && { out "UDFALD: udkast — PR'et er markeret som udkast; linjen merger ikke et udkast · $url"; exit 1; }
[ "$(jq -r .reviewDecision <<<"$pr")" = "CHANGES_REQUESTED" ] && { out "UDFALD: ændringer ønsket — en reviewer har bedt om ændringer på GitHub · $url"; exit 1; }

# Grenen skal være på højde med standardgrenen (agentic-live-www's ruleset kræver det),
# og checks skal være kørt på DET head der merges. Et almindeligt feature-PR kører
# repoets hurtige checks; e2e hører til releasen, ikke til PR'et (Poul, 30/12).
# RELEASE_LABEL kan sættes for et repo der alligevel kræver en trigger-label; tom
# (standard) betyder ingen label.
since=""
update_branch() {
  out "Grenen er bagud — opdaterer den fra standardgrenen …"
  gh pr update-branch "$num" --repo "$REPO" >/dev/null 2>&1 \
    || { out "UDFALD: konflikt — grenen kunne ikke opdateres automatisk · $url"; exit 1; }
  updates=$((updates + 1))
  head_changed_at=$(date +%s)
  sleep 20
}
updates=0
head_changed_at=$(date +%s)
# Lige efter at main har flyttet sig (fx når linjen netop har merget et andet kort) svarer
# GitHub UNKNOWN i et stykke tid. Vent på et rigtigt svar, ellers bliver en bagud gren
# ikke opdateret, og dens gamle røde checks stopper kortet.
for _ in $(seq 1 12); do
  [ "$(jq -r .mergeStateStatus <<<"$pr")" != "UNKNOWN" ] && break
  sleep 10; pr="$(view)" || fail_setup "gh pr view #$num fejlede"
done
[ "$(jq -r .mergeStateStatus <<<"$pr")" = "BEHIND" ] && update_branch
if [ -n "$RELEASE_LABEL" ]; then
  labels="$(gh label list --repo "$REPO" --limit 200 --json name -q '.[].name' 2>/dev/null || true)"
  if grep -qx -- "$RELEASE_LABEL" <<<"$labels"; then
    gh api -X DELETE "repos/$REPO/issues/$num/labels/$RELEASE_LABEL" >/dev/null 2>&1 || true
    gh api -X POST "repos/$REPO/issues/$num/labels" -f "labels[]=$RELEASE_LABEL" >/dev/null 2>&1 \
      || fail_setup "kunne ikke sætte labelen $RELEASE_LABEL"
    since="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    out "Satte $RELEASE_LABEL."
    sleep 30
  fi
fi

# Vent på checks der stadig kører, og på at GitHub har regnet mergebarheden ud.
deadline=$(( $(date +%s) + WAIT_MINUTES * 60 ))
while :; do
  pr="$(view)" || fail_setup "gh pr view #$num fejlede"
  # Er grenen eller beskrivelsen ændret siden opslaget, er det ikke længere kortets PR.
  if ! jq -e --arg b "$BRANCH" --arg m "$MARKER" \
      '.headRefName == $b and .isCrossRepository == false and ((.body // "") | contains($m))' <<<"$pr" >/dev/null; then
    out "UDFALD: fejl — PR #$num har ikke længere kortets gren eller markør · $url"; exit 2
  fi
  state="$(jq -r .state <<<"$pr")"
  case "$state" in
    MERGED) out "UDFALD: merget — merget på GitHub undervejs · $url"; exit 0 ;;
    CLOSED) out "UDFALD: lukket — PR'et blev lukket uden merge · $url"; exit 1 ;;
  esac
  # En kladde undervejs er et menneskes «vent»: stop i stedet for at merge den.
  [ "$(jq -r .isDraft <<<"$pr")" = "true" ] && { out "UDFALD: udkast — PR'et blev sat som udkast undervejs; linjen merger ikke · $url"; exit 1; }
  # Er en anden merget imens, er grenen bagud igen: opdatér (højst 3 gange) og vent på nye checks.
  # (Lige efter linjens EGEN opdatering kan GitHub stadig vise den gamle BEHIND; giv det et minut.)
  if [ "$(jq -r .mergeStateStatus <<<"$pr")" = "BEHIND" ] \
     && { [ "$updates" -eq 0 ] || [ $(( $(date +%s) - head_changed_at )) -ge 60 ]; }; then
    [ "$updates" -ge 3 ] && { out "UDFALD: bagud — grenen blev ved med at komme bagud (andre merger samtidig) · $url"; exit 1; }
    update_branch; continue
  fi
  mergeable="$(jq -r .mergeable <<<"$pr")"
  [ "$mergeable" = "CONFLICTING" ] && { out "UDFALD: konflikt — PR'et kan ikke merges uden at løse konflikter · $url"; exit 1; }

  # Checks læses fra statusCheckRollup på samme opslag: en fejl der giver tomt svar må
  # ikke kunne læses som «ingen checks». Et element er enten en CheckRun
  # (status/conclusion) eller en StatusContext (state).
  # Samme check kan stå flere gange (kørslen før og efter labelen); kun den nyeste tæller.
  pr="$(jq '.statusCheckRollup = ([.statusCheckRollup[]?
            | . + {_k: (.name // .context // "?"), _t: (.startedAt // .createdAt // .completedAt // "")}]
          | group_by(._k) | map(sort_by(._t) | last | del(._k, ._t)))' <<<"$pr")"
  # Efter labelen tæller kun kørsler der er startet efter den. Den forrige kørsels røde
  # release-gate må ikke stoppe kortet, før den nye kørsel har nået at dukke op.
  if [ -n "$since" ]; then
    pr="$(jq --arg s "$since" '.statusCheckRollup = [.statusCheckRollup[]?
            | select((.startedAt // .createdAt // "") >= $s)]' <<<"$pr")"
    if [ "$(jq '.statusCheckRollup | length' <<<"$pr")" -eq 0 ]; then
      [ "$(date +%s)" -ge "$deadline" ] && { out "UDFALD: ventetid udløbet — ingen checks startede efter $RELEASE_LABEL · $url"; exit 1; }
      out "venter: ingen nye checks endnu efter $RELEASE_LABEL …"; sleep 30; continue
    fi
  fi
  # Ingen checks på dette head endnu (typisk lige efter en opdatering af grenen): vent.
  # Rulesettet har admin-bypass, så GitHub kan ikke regnes med til at afvise et merge
  # uden checks. Har repoet slet ingen CI, merges der efter NO_CHECKS_GRACE_SECONDS.
  if [ "$(jq '.statusCheckRollup | length' <<<"$pr")" -eq 0 ]; then
    if [ $(( $(date +%s) - head_changed_at )) -lt "$NO_CHECKS_GRACE_SECONDS" ]; then
      out "venter: ingen checks på det nye head endnu …"; sleep 20; continue
    fi
    [ "$updates" -gt 0 ] && { out "UDFALD: ingen checks — ingen CI startede på det opdaterede head · $url"; exit 1; }
  fi
  red="$(jq -r '[.statusCheckRollup[]? | select(
            (.conclusion // "" | IN("FAILURE","CANCELLED","TIMED_OUT","ACTION_REQUIRED","STARTUP_FAILURE"))
            or (.state // "" | IN("FAILURE","ERROR")))
          | (.name // .context // "?")] | join(", ")' <<<"$pr")"
  [ -n "$red" ] && { out "UDFALD: røde checks — $red · $url"; exit 1; }
  pending="$(jq '[.statusCheckRollup[]? | select(
            (has("status") and .status != "COMPLETED")
            or (.state // "" | IN("PENDING","EXPECTED")))] | length' <<<"$pr")"

  if [ "$pending" -eq 0 ] && [ "$mergeable" = "MERGEABLE" ]; then
    break
  fi
  if [ "$(date +%s)" -ge "$deadline" ]; then
    out "UDFALD: ventetid udløbet — efter $WAIT_MINUTES min: $pending check(s) kører stadig, mergeable=$mergeable · $url"
    exit 1
  fi
  out "venter: $pending check(s) kører, mergeable=$mergeable …"
  sleep 30
done

out ""
out ">>> Merger #$num «$(jq -r .title <<<"$pr")» fra $(jq -r .headRefName <<<"$pr") @ $(jq -r '.headRefOid[0:12]' <<<"$pr")"
if [ "$DRY_RUN" = "1" ]; then
  out "UDFALD: tørløb — ville squash-merge nu · $url"
  exit 0
fi
# --repo gør at gh ikke rører den lokale checkout (ingen skift af gren).
# --match-head-commit: GitHub merger kun hvis grenen stadig står på den commit hvis
# checks lige blev læst. Er der pushet noget nyt imens, afviser GitHub — hellere
# «Stoppet» end at merge noget ingen har set checks for.
head_sha="$(jq -r .headRefOid <<<"$pr")"
[ -n "$head_sha" ] && [ "$head_sha" != "null" ] || fail_setup "kunne ikke læse PR'ets head-commit"
merge_err="$(gh pr merge "$num" --repo "$REPO" --squash --delete-branch --match-head-commit "$head_sha" 2>&1 >/dev/null)"
merge_rc=$?

# Beviset er GitHubs tilstand bagefter, ikke exit-koden fra merge-kaldet.
pr="$(view)" || fail_setup "gh pr view #$num fejlede efter merge"
if [ "$(jq -r .state <<<"$pr")" = "MERGED" ]; then
  out "UDFALD: merget — squash-merget af linjen · $url"
  exit 0
fi
echo "$merge_err" | tail -3
out "UDFALD: ikke merget — gh pr merge gav exit $merge_rc, mergeStateStatus=$(jq -r .mergeStateStatus <<<"$pr") (fx krævet review eller branch protection) · $url"
exit 1
