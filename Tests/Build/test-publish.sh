#!/bin/bash
# Exercise release preparation in a scratch repository. Stop at the build boundary.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/Scripts/internal" "$tmp/Sources/IrnBruHelper"
cp Scripts/publish.sh "$tmp/Scripts/"
cp Scripts/internal/{check-component-versions.py,component-versions.json,release-review.json} "$tmp/Scripts/internal/"
cd "$tmp"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
git init -qb main
git config user.name Tester
git config user.email tester@example.org
git remote add origin https://github.com/irnbru-pm/irnbru.git
echo 0.1.0 > VERSION
echo /Build/ > .gitignore
printf '#!/bin/bash\necho build-started\nexit 1\n' > Scripts/build-app.sh
chmod +x Scripts/build-app.sh
git add .
git commit -qm base
git tag v0.1.0
echo change > Sources/IrnBruHelper/example.swift
git add .
git commit -qm change

git() {
  case "$1" in
    ls-remote)
      if [[ $3 == refs/heads/main ]]; then printf '%s\trefs/heads/main\n' "$(command git rev-parse HEAD)"; fi ;;
    fetch) command git fetch -q . "$4" ;;
    push) echo "$*" >> .git/pushes ;;
    *) command git "$@" ;;
  esac
}
gh() {
  [[ $1 == release && $2 == list ]] || exit 99
  echo '[{"tagName":"v0.1.0","isDraft":false,"isPrerelease":false}]'
}
codex() {
  echo called >> .git/reviews
  while [[ $1 != -o ]]; do shift; done
  printf '%s\n' "$response" > "$2"
}
export -f git gh codex
export BRU_RUN=1 AV_SCRIPT_PATH="$PWD/Scripts/publish.sh"
publish() {
  if bash Scripts/publish.sh --version v0.2.0 > .git/result 2>&1; then exit 1; fi
  grep -q "$1" .git/result || { cat .git/result; exit 1; }
}
export response='{"notes":"Test notes","bump":["unknown"]}'
publish 'Invalid component list'
[[ -z $(git status --porcelain) && ! -e .git/pushes ]]
response='{"notes":"Test notes","bump":["IrnBruAWS"]}'
publish build-started
[[ $(<VERSION) == 0.2.0 && $(git log -1 --format=%b) == 'Test notes' ]]
catalog=Scripts/internal/component-versions.json
git show "v0.1.0:$catalog" | jq '.bru += 1 | .IrnBruHelper += 1 | .IrnBruAWS += 1' | diff - "$catalog"
[[ $(git diff --name-only HEAD^ HEAD) == "$catalog"$'\nVERSION' ]]
publish build-started
[[ $(wc -l < .git/reviews) -eq 2 && $(wc -l < .git/pushes) -eq 1 ]]
git tag -f v0.1.0 "$(git commit-tree 'HEAD^{tree}' -m divergent)"
publish 'previous release is outside main history'
