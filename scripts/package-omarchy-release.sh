#!/usr/bin/env bash
# Packs Noodle for Omarchy for release: Noodle-Omarchy.tar.gz, holding the plugin's noodle folder to unpack
# into ~/.config/omarchy/plugins, and its checksum, in dist/omarchy-VERSION or the folder given.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
plugin="$root/Omarchy/noodle"

version=$(tr -d '[:space:]' < "$root/Omarchy/VERSION")
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Omarchy/VERSION is not X.Y.Z: $version" >&2; exit 1; }
# Omarchy shows the manifest's version, so it must be the one released.
manifest=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["version"])' "$plugin/manifest.json")
[[ $manifest == "$version" ]] || { echo "The plugin's manifest says $manifest; Omarchy/VERSION says $version" >&2; exit 1; }
# Omarchy refuses a plugin with a link inside it.
link=$(find "$plugin" -type l -print -quit)
[[ -z $link ]] || { echo "Omarchy refuses links inside a plugin: $link" >&2; exit 1; }

out=${1:-$root/dist/omarchy-$version}
mkdir -p "$out"
archive=Noodle-Omarchy.tar.gz
[[ ! -e $out/$archive ]] || { echo "$out/$archive exists; never replace a packed release" >&2; exit 1; }
tar -C "$root/Omarchy" --sort=name --owner=0 --group=0 --numeric-owner -czf "$out/$archive" noodle
(cd "$out" && sha256sum "$archive" > "$archive.sha256")
echo "$out/$archive"
