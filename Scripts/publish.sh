#!/opt/bru/bin/bru run -- /bin/bash
# --- irnbru
# policies:
#   gh: write
#   git-ssh: write
# secrets:
#   - keyring/apple-notarization/mxcl@me.com
# ---
# shellcheck shell=bash disable=SC1008,SC2096
set -euo pipefail

usage() {
  echo 'Usage: Scripts/publish.sh [--replace] --version v0.X.Y'
  echo 'Build, notarize and publish from a clean main checkout.'
  echo 'Run bru bless Scripts/publish.sh before first use and after script changes.'
}
fail() { echo "error: $*" >&2; exit 1; }

replace=false
if [[ ${1:-} == --replace ]]; then replace=true; shift; fi
case "$#:${1:-}" in
  1:--help|1:-h) usage; exit 0 ;;
  2:--version) version=${2#v} ;;
  *) usage >&2; exit 64 ;;
esac
[[ $version =~ ^0\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || fail 'expected 0.MINOR.PATCH'
tag="v$version"
[[ ${BRU_RUN:-} == 1 && -n ${AV_SCRIPT_PATH:-} ]] || fail 'run this script through bru'
export PATH="/opt/bru/bin:$PATH"
# Keep the optional notarization password out of build and GitHub subprocesses.
export -n APPLE_PASSWORD
cd "$(dirname "$AV_SCRIPT_PATH")/.."
repo=irnbru-pm/irnbru
public_repo="https://github.com/$repo.git"
case "$(git remote get-url origin)" in
  git@github.com:irnbru-pm/irnbru.git|https://github.com/irnbru-pm/irnbru.git) ;;
  *) fail "expected $repo origin" ;;
esac
[[ $(git branch --show-current) == main && -z $(git status --porcelain) ]] || fail 'expected a clean main checkout'
head=$(git rev-parse HEAD)
[[ $(git ls-remote "$public_repo" refs/heads/main) == "$head"$'\trefs/heads/main' ]] || fail 'main must match GitHub'

releases=$(gh release list --repo "$repo" --limit 100 --json tagName,isDraft,isPrerelease)
previous=$(jq -r '[.[] | select(.isDraft == false and .isPrerelease == false)][0].tagName // empty' <<<"$releases")
ref="refs/tags/$tag"
old_ref=$(git ls-remote "$public_repo" "$ref")
replacement="$tag-local-$head"
if $replace; then
  if [[ ! ( ( $previous == "$tag" && -n $old_ref ) || ( $previous == "$version" && -z $old_ref ) ) ]]; then
    if [[ $old_ref != "$head"$'\t'"$ref" ]] || ! jq -e --arg tag "$replacement" '
      any(.[]; .tagName == $tag and .isDraft)
    ' <<<"$releases" >/dev/null; then
      fail 'only the latest public release may be replaced'
    fi
    echo "Resuming replacement of $version from its staged draft."
  fi
  if [[ ${previous#v} == "$version" ]]; then
    [[ $(gh release view "$previous" --repo "$repo" --json isImmutable --jq .isImmutable) == false ]] ||
      fail 'the release is immutable'
  fi
else
  [[ -z $old_ref ]] || fail "tag $tag already exists"
  jq -e --arg version "$version" 'all(.[]; (.tagName | ltrimstr("v")) != $version)' <<<"$releases" >/dev/null ||
    fail "release $tag already exists"
  python3 - "$version" "${previous#v}" <<'PYTHON'
import sys

current, previous = sys.argv[1:]
if previous and tuple(map(int, current.split("."))) <= tuple(map(int, previous.split("."))):
    sys.exit("version must increase")
PYTHON
fi

previous_commit=
if [[ -n $previous ]]; then
  git fetch --quiet "$public_repo" "refs/tags/$previous"
  previous_commit=$(git rev-parse 'FETCH_HEAD^{commit}')
  # A rebase can leave the published tag off main. Compare the shipped tree below.
  git merge-base "$previous_commit" "$head" >/dev/null || fail 'previous release shares no history with main'
fi
python3 Scripts/internal/check-component-versions.py "$head" --previous "$previous_commit"

output="$PWD/Build/releases/$version/$head"
mkdir -p "$output"
tmp=$(mktemp -d "$output/stage.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
dmg="IrnBru-$version.dmg"
if [[ ! -f $output/$dmg ]]; then
  if ! IRNBRU_APP_VERSION="$version" Scripts/build-app.sh --stage --release >"$output/build.log" 2>&1; then
    tail -80 "$output/build.log" >&2
    exit 1
  fi
  app=$(tail -1 "$output/build.log")
  codesign --verify --deep --strict "$app"
  mkdir "$tmp/image"
  ditto "$app" "$tmp/image/IrnBru.app"
  hdiutil create -srcfolder "$tmp/image" -volname IrnBru -format UDZO "$tmp/$dmg"
  codesign --sign "${IRNBRU_SIGNING_IDENTITY:-Developer ID Application: Max Howell (ZU76A67LGU)}" --timestamp "$tmp/$dmg"

  if [[ -n ${IRNBRU_NOTARY_PROFILE:-} ]]; then
    xcrun notarytool submit "$tmp/$dmg" --keychain-profile "$IRNBRU_NOTARY_PROFILE" --wait --output-format json > "$output/notary.json"
  else
    apple_id=${APPLE_USERNAME:-mxcl@me.com}
    password=${APPLE_PASSWORD:-$(/opt/bru/bin/keyring get apple-notarization "$apple_id")}
    xcrun notarytool submit "$tmp/$dmg" --apple-id "$apple_id" --team-id "${APPLE_TEAM_ID:-ZU76A67LGU}" --password "$password" --wait --output-format json > "$output/notary.json"
    unset password APPLE_PASSWORD
  fi
  jq -e '.status == "Accepted"' "$output/notary.json" >/dev/null || fail "notarization failed, see $output/notary.json"
  xcrun stapler staple "$tmp/$dmg"
  xcrun stapler validate "$tmp/$dmg"
  mv "$tmp/$dmg" "$output/$dmg"
fi
codesign --verify --strict -R '=anchor apple generic and certificate leaf[subject.OU] = "ZU76A67LGU"' "$output/$dmg"
xcrun stapler validate "$output/$dmg"

notes=()
if [[ -n ${IRNBRU_RELEASE_NOTES_FILE:-} ]]; then
  notes=(--notes-file "$IRNBRU_RELEASE_NOTES_FILE")
else
  notes=(--generate-notes)
fi
digest="sha256:$(shasum -a 256 "$output/$dmg" | awk '{print $1}')"
if $replace; then
  if ! jq -e --arg tag "$replacement" 'any(.[]; .tagName == $tag and .isDraft)' <<<"$releases" >/dev/null; then
    gh release create "$replacement" "$output/$dmg" --repo "$repo" --target "$head" --title "IrnBru $version" --draft "${notes[@]}"
  fi
  gh release view "$replacement" --repo "$repo" --json isDraft,targetCommitish,assets |
    jq -e --arg head "$head" --arg name "$dmg" --arg digest "$digest" '
      .isDraft and .targetCommitish == $head
      and (.assets | length == 1 and .[0].name == $name and .[0].digest == $digest)
    ' >/dev/null || fail 'replacement draft does not match the local DMG'
  old_sha=${old_ref%%$'\t'*}
  if [[ $old_sha != "$head" ]]; then git push --force-with-lease="$ref:$old_sha" origin "$head:$ref"; fi
  if [[ ${previous#v} == "$version" ]]; then gh release delete "$previous" --repo "$repo" --yes; fi
  gh release edit "$replacement" --repo "$repo" --tag "$tag" --draft=false --latest
else
  gh release create "$tag" "$output/$dmg" --repo "$repo" --target "$head" --title "IrnBru $version" --latest "${notes[@]}"
fi
gh release view "$tag" --repo "$repo" --json isDraft,isImmutable,isPrerelease,assets |
  jq -e --arg name "$dmg" --arg digest "$digest" '
    .isDraft == false and .isImmutable == false and .isPrerelease == false
    and any(.assets[]; .name == $name and .digest == $digest)
  ' >/dev/null || fail 'published release does not match the local DMG and release policy'
[[ $(git ls-remote "$public_repo" "$ref") == "$head"$'\t'"$ref" ]] || fail 'release tag points at a different commit'
