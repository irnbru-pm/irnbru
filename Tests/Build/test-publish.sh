#!/bin/bash
# Exercise release preparation in a scratch repository. Mock builds, signing and GitHub.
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
cat > Scripts/build-app.sh <<'EOF'
#!/bin/bash
set -eu
[[ -f .git/package ]] || { echo build-started; exit 1; }
app="$PWD/Build/IrnBru.app"
mkdir -p "$app/Contents/MacOS"
printf '#!/bin/bash\necho bru %s\n' "$(<VERSION)" > "$app/Contents/MacOS/bru"
chmod +x "$app/Contents/MacOS/bru"
echo "$app"
EOF
cat > Scripts/internal/build-dmg.sh <<'EOF'
#!/bin/bash
set -eu
[[ -f $1/validated ]]
echo fixture > "$2"
EOF
chmod +x Scripts/{build-app,internal/build-dmg}.sh
git add .
git commit -qm base
git tag v0.1.0
echo change > Sources/IrnBruHelper/example.swift
git add .
git commit -qm change

git() {
  case "$1" in
    ls-remote)
      if [[ -f .git/published && $3 == refs/tags/v1.0.0-rc.1 ]]; then
        printf '%s\t%s\n' "$(command git rev-parse HEAD)" "$3"
      elif [[ $3 == refs/heads/main ]]; then printf '%s\trefs/heads/main\n' "$(command git rev-parse HEAD)"; fi ;;
    fetch) command git fetch -q . "$4" ;;
    push) echo "$*" >> .git/pushes ;;
    *) command git "$@" ;;
  esac
}
gh() {
  case "$1 $2" in
    'release list') echo "$releases" ;;
    'release create')
      if [[ $3 == v1.0.0-rc.2 ]]; then echo reached-publication; exit 1; fi
      [[ $3 == v1.0.0-rc.1 && " $* " == *" --prerelease --latest=false "* && " $* " != *" --latest "* ]] || exit 99
      shasum -a 256 "$4" | awk '{print $1}' > .git/published ;;
    'release view')
      jq -n --arg digest "sha256:$(cat .git/published)" \
        '{isDraft:false,isImmutable:false,isPrerelease:true,assets:[{name:"IrnBru-1.0.0-rc.1.dmg",digest:$digest}]}' ;;
    *) exit 99 ;;
  esac
}
export releases='[{"tagName":"v0.1.0","isDraft":false,"isPrerelease":false}]'
codex() {
  echo called >> .git/reviews
  while [[ $1 != -o ]]; do shift; done
  printf '%s\n' "$response" > "$2"
}
export -f git gh codex
export BRU_RUN=1 AV_SCRIPT_PATH="$PWD/Scripts/publish.sh"
publish() {
  if bash Scripts/publish.sh --version "${2:-v0.2.0}" > .git/result 2>&1; then exit 1; fi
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
publish 'expected 0.MINOR.PATCH' v1.0.0-rc1
publish 'expected 0.MINOR.PATCH' v1.0.0-rc.0
publish 'expected 0.MINOR.PATCH' v1.0.0-rc.01
if bash Scripts/publish.sh --replace --version v1.0.0-rc.1 > .git/result 2>&1; then exit 1; fi
grep -q 'new RC number' .git/result
publish build-started v1.0.0-rc.1
[[ $(<VERSION) == 1.0.0-rc.1 ]]
# Resume from a synthetic cached artifact and verify the final release flags and digest.
plutil() { cat VERSION; }
codesign() { return 0; }
xcrun() {
  case "$1 $2" in
    'notarytool submit')
      [[ -s $3 && $4 == --keychain-profile && $5 == fixture ]] || exit 99
      echo "submit ${3##*.}" >> .git/notary
      echo "{\"status\":\"$result\"}" ;;
    'stapler staple') echo "staple ${3##*.}" >> .git/notary ;;
    'stapler validate')
      [[ -f .git/package ]] || return 0
      echo "validate ${3##*.}" >> .git/notary
      if [[ $3 == *.app ]]; then touch "$3/validated"; fi ;;
    *) exit 99 ;;
  esac
}
export -f plutil codesign xcrun
output="Build/releases/1.0.0-rc.1/$(git rev-parse HEAD)"
echo fixture > "$output/IrnBru-1.0.0-rc.1.dmg"
bash Scripts/publish.sh --version v1.0.0-rc.1
[[ -s .git/published ]]
git tag v1.0.0-rc.1
releases=$(jq '. + [{tagName:"v1.0.0-rc.1",isPrerelease:true,isDraft:false}]' <<<"$releases")
prior=$(jq .bru "$catalog")
publish build-started v1.0.0-rc.2
[[ $(jq .bru "$catalog") == $((prior + 1)) ]]
# Exercise a fresh build, including failure before the image is created.
touch .git/package
export IRNBRU_NOTARY_PROFILE=fixture result=Invalid
publish 'app-notary.json' v1.0.0-rc.2
[[ $(<.git/notary) == 'submit zip' ]]
result=Accepted
: > .git/notary
publish reached-publication v1.0.0-rc.2
[[ $(<.git/notary) == $'submit zip\nstaple app\nvalidate app\nsubmit dmg\nstaple dmg\nvalidate dmg\nvalidate dmg' ]]

releases=$(jq '. + [{tagName:"v1.0.0-rc.10",isPrerelease:true,isDraft:false}]' <<<"$releases")
publish 'candidate number must increase' v1.0.0-rc.3
rm .git/package
saved=$releases
releases=$(jq 'reverse | .[0].isPrerelease=false' <<<"$releases")
publish 'candidate number must increase' v1.0.0-rc.6
publish 'version must increase' v0.9.0
git tag v1.0.0-rc.10
publish build-started v1.0.0-rc.11
releases=$saved
git tag -f v0.1.0 "$(git commit-tree 'HEAD^{tree}' -m divergent)"
publish 'previous release is outside main history'
