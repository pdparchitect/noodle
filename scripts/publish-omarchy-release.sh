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
if command -v sha256sum >/dev/null; then
    checksum=(sha256sum -c)
else
    checksum=(shasum -a 256 -c)
fi
(cd "$assets" && "${checksum[@]}" "$archive.sha256")
files=("$assets/$archive" "$assets/$archive.sha256")
[[ -s $notes ]]

# The channel is a marker, not a version tag, and never becomes the repository's latest release.
download="https://github.com/$repo/releases/download/$channel"
page="Noodle for Omarchy $version. [Download]($download/$archive) · [Release notes](https://github.com/$repo/releases/tag/$tag)"
python3 "$root/scripts/publish_channel.py" "$tag" "$channel" "Noodle for Omarchy $version" "$notes" "$page" "${files[@]}"
