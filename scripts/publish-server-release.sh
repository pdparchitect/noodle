#!/bin/zsh
# Publishes Noodle Server's prepared release from dist/server-VERSION: the immutable server-vVERSION
# release, then the server-latest channel whose fixed-name downloads the README links to.
set -euo pipefail
project_root="${0:A:h:h}"
version="${1:?Usage: scripts/publish-server-release.sh VERSION NOTES}"
notes="${2:?Pass the release notes file}"
[[ "$version" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || exit 1
[[ "$version" == "$(tr -d '[:space:]' < "$project_root/Server/VERSION")" ]] || exit 1
tag="server-v$version"
channel="server-latest"
repo="pdparchitect/noodle"
assets="$project_root/dist/server-$version"
# Linux's and Windows's for each processor, and the Mac's; and Noodle Server Computer, ncomputerd's, Noodle Server
# Applet, nappletd's, and Noodle Server Browser, nbrowserd's, for each Linux processor, with the source of what each
# carries.
files=()
for archive in Noodle-Server-linux-arm64.tar.gz Noodle-Server-linux-x86_64.tar.gz Noodle-Server-macos-arm64.zip \
    Noodle-Server-windows-arm64.zip Noodle-Server-windows-x86_64.zip \
    Noodle-Server-Computer-linux-arm64.tar.gz Noodle-Server-Computer-linux-x86_64.tar.gz \
    Noodle-Server-Computer-linux-arm64-sources.tar.gz Noodle-Server-Computer-linux-x86_64-sources.tar.gz \
    Noodle-Server-Applet-linux-arm64.tar.gz Noodle-Server-Applet-linux-x86_64.tar.gz \
    Noodle-Server-Applet-linux-arm64-sources.tar.gz Noodle-Server-Applet-linux-x86_64-sources.tar.gz \
    Noodle-Server-Browser-linux-arm64.tar.gz Noodle-Server-Browser-linux-x86_64.tar.gz \
    Noodle-Server-Browser-linux-arm64-sources.tar.gz Noodle-Server-Browser-linux-x86_64-sources.tar.gz; do
    [[ -s "$assets/$archive" && -s "$assets/$archive.sha256" ]]
    (cd "$assets"; sha256sum -c "$archive.sha256")
    files+=("$assets/$archive" "$assets/$archive.sha256")
done
[[ -s "$notes" ]]
[[ "$(gh api "repos/$repo" --jq .private)" == false ]]
# Refuse to replace immutable published assets, or regress the stable channel.
if gh release view "$tag" --repo "$repo" >/dev/null 2>&1; then
    print -u2 "Release $tag already exists. Do not overwrite published archives; inspect and repair a failed promotion separately."; exit 1
fi
channel_title="$(gh release view "$channel" --repo "$repo" --json name --jq .name 2>/dev/null || true)"
if [[ -n "$channel_title" ]]; then
    previous="${channel_title#Noodle Server }"
    [[ "$previous" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || { print -u2 'Unrecognized Server channel version'; exit 1; }
    autoload -Uz is-at-least
    is-at-least "$previous" "$version" || { print -u2 'Refusing to roll back the Server channel'; exit 1; }
fi
gh release create "$tag" "${files[@]}" \
    --repo "$repo" --verify-tag --draft --latest=false --title "Noodle Server $version" --notes-file "$notes"
gh release edit "$tag" --repo "$repo" --draft=false --latest=false

# The channel is a marker, not a version tag, and never becomes the repository's latest release.
download="https://github.com/$repo/releases/download/$channel/Noodle-Server"
page="Noodle Server $version. [Download ZIP for Apple silicon]($download-macos-arm64.zip) · Linux on [arm64]($download-linux-arm64.tar.gz) · [x86_64]($download-linux-x86_64.tar.gz) · Windows on [arm64]($download-windows-arm64.zip) · [x86_64]($download-windows-x86_64.zip) · Noodle Server Computer for Linux on [arm64]($download-Computer-linux-arm64.tar.gz) · [x86_64]($download-Computer-linux-x86_64.tar.gz) · Noodle Server Applet for Linux on [arm64]($download-Applet-linux-arm64.tar.gz) · [x86_64]($download-Applet-linux-x86_64.tar.gz) · [Release notes](https://github.com/$repo/releases/tag/$tag)"
if [[ -z "$channel_title" ]]; then
    gh release create "$channel" "${files[@]}" \
        --repo "$repo" --target "$(git -C "$project_root" rev-parse "$tag^{commit}")" \
        --draft --latest=false --title "Noodle Server $version" --notes "$page"
    gh release edit "$channel" --repo "$repo" --draft=false --latest=false
else
    gh release upload "$channel" "${files[@]}" --repo "$repo" --clobber
    gh release edit "$channel" --repo "$repo" --latest=false --title "Noodle Server $version" --notes "$page"
fi
