#!/usr/bin/env bash
# Sources ind i et andet script: sørger for at `gh` findes og er logget ind.
#
#   source "$(dirname "$0")/gh-env.sh"
#
# 1. `gh` hentes fra cli/cli's GitHub-release og tjekkes mod releasens checksumfil,
#    medmindre netop den version allerede ligger i $HOME/.local/bin. Den lægges dér,
#    og PATH eksporteres HER, forrest, så den slår billedets egen `gh`. Et kodetrin er
#    ét `bash -lc`, og en login-shell tager kun ~/.local/bin med hvis mappen fandtes da
#    shellen startede — ellers exit 127.
# 2. GH_TOKEN sættes fra git's credential helper. `gh` bruger ikke git's helper selv,
#    men devcontaineren har en helper der henter et token til netop projektets repo fra
#    runnerens socket. Tokenet udskrives aldrig.
#
# Fejler noget, returnerer funktionen 2 og skriver én linje på stderr.

GH_VERSION="${GH_VERSION:-2.108.0}"

alp_gh_env() {
  local bin="$HOME/.local/bin"
  mkdir -p "$bin"
  export PATH="$bin:$PATH"

  # Altid den fastlåste version i $bin, også når billedet har en anden `gh`: Debians
  # pakke er 2.23, og `gh pr checks --json` kom først senere.
  if ! "$bin/gh" --version 2>/dev/null | grep -q "gh version ${GH_VERSION} "; then
    local arch
    case "$(uname -m)" in
      x86_64) arch=amd64 ;;
      aarch64|arm64) arch=arm64 ;;
      *) echo "gh-env: ukendt arkitektur $(uname -m)" >&2; return 2 ;;
    esac
    local work base tgz
    work="$(mktemp -d)"
    base="https://github.com/cli/cli/releases/download/v${GH_VERSION}"
    tgz="gh_${GH_VERSION}_linux_${arch}.tar.gz"
    if ! ( cd "$work" && curl -fsSL -O "$base/$tgz" && curl -fsSL -o sums "$base/gh_${GH_VERSION}_checksums.txt" \
           && grep " $tgz\$" sums | sha256sum -c --quiet - && tar -xzf "$tgz" \
           && install -m 755 "gh_${GH_VERSION}_linux_${arch}/bin/gh" "$bin/gh" ); then
      rm -rf "$work"; echo "gh-env: kunne ikke installere gh $GH_VERSION" >&2; return 2
    fi
    rm -rf "$work"
  fi

  if [ -z "${GH_TOKEN:-}" ]; then
    local token
    # GIT_TERMINAL_PROMPT=0: giver socketen intet svar, skal git fejle — ikke stå og
    # vente på et brugernavn i en agents terminal.
    token="$(printf 'protocol=https\nhost=github.com\n\n' | GIT_TERMINAL_PROMPT=0 git credential fill 2>/dev/null | sed -n 's/^password=//p')"
    if [ -z "$token" ]; then
      echo "gh-env: git's credential helper gav intet GitHub-token (mangler runnerens socket?)" >&2
      return 2
    fi
    export GH_TOKEN="$token"
  fi
  # Repoet tages fra checkoutens origin, så hvert gh-kald rammer projektets repo uden
  # at gh selv skal gætte (og uden at et agentkald glemmer --repo).
  if [ -z "${GH_REPO:-}" ]; then
    local origin
    origin="$(git remote get-url origin 2>/dev/null || true)"
    origin="${origin%.git}"
    case "$origin" in
      *github.com[:/]*) export GH_REPO="${origin##*github.com[:/]}" ;;
    esac
  fi
  export GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 GH_SPINNER_DISABLED=1 NO_COLOR=1
  return 0
}

alp_gh_env
