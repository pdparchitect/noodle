#!/usr/bin/env bash
# Publishes Noodle for Omarchy's prepared release from dist/omarchy-VERSION: the immutable omarchy-vVERSION
# release, then the omarchy-latest channel whose fixed-name download the README links to.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
version="${1:?Usage: scripts/publish-omarchy-release.sh VERSION NOTES}"
notes="${2:?Pass the release notes file}"
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1
[[ $version == "$(tr -d '[:space:]' < "$root/Omarchy/VERSION")" ]] || exit 1
tag="omarchy-v$version"
channel="omarchy-latest"
repo="pdparchitect/noodle"
assets="$root/dist/omarchy-$version"
archive="Noodle-Omarchy.tar.gz"
[[ -s $assets/$archive && -s $assets/$archive.sha256 ]]
(cd "$assets" && sha256sum -c "$archive.sha256")
files=("$assets/$archive" "$assets/$archive.sha256")
[[ -s $notes ]]
[[ "$(gh api "repos/$repo" --jq .private)" == false ]]
# Refuse to replace immutable published assets, or regress the stable channel.
if gh release view "$tag" --repo "$repo" >/dev/null 2>&1; then
    echo "Release $tag already exists. Do not overwrite published archives; inspect and repair a failed promotion separately." >&2
    exit 1
fi
channel_title="$(gh release view "$channel" --repo "$repo" --json name --jq .name 2>/dev/null || true)"
if [[ -n $channel_title ]]; then
    previous="${channel_title#Noodle for Omarchy }"
    [[ $previous =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo 'Unrecognized Omarchy channel version' >&2; exit 1; }
    [[ "$(printf '%s\n%s\n' "$previous" "$version" | sort -V | tail -1)" == "$version" ]] ||
        { echo 'Refusing to roll back the Omarchy channel' >&2; exit 1; }
fi
gh release create "$tag" "${files[@]}" \
    --repo "$repo" --verify-tag --draft --latest=false --title "Noodle for Omarchy $version" --notes-file "$notes"
gh release edit "$tag" --repo "$repo" --draft=false --latest=false

# The channel is a marker, not a version tag, and never becomes the repository's latest release.
download="https://github.com/$repo/releases/download/$channel"
page="Noodle for Omarchy $version. [Download]($download/$archive) · [Release notes](https://github.com/$repo/releases/tag/$tag)"
if [[ -z $channel_title ]]; then
    gh release create "$channel" "${files[@]}" \
        --repo "$repo" --target "$(git -C "$root" rev-parse "$tag^{commit}")" \
        --draft --latest=false --title "Noodle for Omarchy $version" --notes "$page"
    gh release edit "$channel" --repo "$repo" --draft=false --latest=false
else
    gh release upload "$channel" "${files[@]}" --repo "$repo" --clobber
    gh release edit "$channel" --repo "$repo" --latest=false --title "Noodle for Omarchy $version" --notes "$page"
fi
