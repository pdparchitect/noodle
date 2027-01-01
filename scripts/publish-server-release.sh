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
if command -v sha256sum >/dev/null; then
    checksum=(sha256sum -c)
else
    checksum=(shasum -a 256 -c)
fi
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
    (cd "$assets"; "${checksum[@]}" "$archive.sha256")
    files+=("$assets/$archive" "$assets/$archive.sha256")
done
[[ -s "$notes" ]]

# The channel is a marker, not a version tag, and never becomes the repository's latest release.
download="https://github.com/$repo/releases/download/$channel/Noodle-Server"
page="Noodle Server $version. [Download ZIP for Apple silicon]($download-macos-arm64.zip) · Linux on [arm64]($download-linux-arm64.tar.gz) · [x86_64]($download-linux-x86_64.tar.gz) · Windows on [arm64]($download-windows-arm64.zip) · [x86_64]($download-windows-x86_64.zip) · Noodle Server Computer for Linux on [arm64]($download-Computer-linux-arm64.tar.gz) · [x86_64]($download-Computer-linux-x86_64.tar.gz) · Noodle Server Applet for Linux on [arm64]($download-Applet-linux-arm64.tar.gz) · [x86_64]($download-Applet-linux-x86_64.tar.gz) · [Release notes](https://github.com/$repo/releases/tag/$tag)"
python3 "$project_root/scripts/publish_channel.py" "$tag" "$channel" "Noodle Server $version" "$notes" "$page" "${files[@]}"
