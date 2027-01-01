#!/bin/zsh
# Publishes a companion's prepared release, from dist/<app>-VERSION: the immutable <app>-vVERSION
# release, then its <app>-latest download channel, whose page is APP/Support/download-page.md with
# {version}, {dmg}, {zip} and {release} filled in. Noodle publishes as the repository's latest release
# instead, in the release workflow.
set -euo pipefail
project_root="${0:A:h:h}"
app="${1:?Usage: scripts/publish-xcode-release.sh APP VERSION NOTES}"
version="${2:?Pass the $app version}"
notes="${3:?Pass the release notes file}"
product="${(L)app}"
# Companions are Noodle APP in APP/; an incubating app is named on its own, in Incubator/APP.
folder="$project_root/$app"; title="Noodle $app"; archive="Noodle-$app-arm64.zip"
if [[ "$app" == Pion ]]; then folder="$project_root/Incubator/Pion"; title=Pion; archive=Pion-arm64.zip; fi
if [[ "$app" == Rook ]]; then folder="$project_root/Incubator/Rook"; title=Rook; archive=Rook-arm64.zip; fi
[[ "$version" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || exit 1
[[ "$version" == "$(tr -d '[:space:]' < "$folder/VERSION")" ]] || exit 1
tag="$product-v$version"
repo="pdparchitect/noodle"
channel="$product-latest"
assets="$project_root/dist/$product-$version"
disk_image="${archive:r}.dmg"
# Pion and Rook publish their guides with each release; the channel's copies keep fixed addresses for their Help menus.
guides=()
if [[ "$app" == Pion || "$app" == Rook ]]; then
    guides=("$assets/$app-Setup-Guide.pdf" "$assets/$app-User-Guide.pdf")
    for guide in $guides; do [[ -s "$guide" ]] || { print -u2 "Missing ${guide:t}"; exit 1; }; done
fi
page="$(<"$folder/Support/download-page.md")"
[[ -s "$assets/$disk_image" && -s "$assets/$disk_image.sha256" ]]
(cd "$assets"; shasum -a 256 -c "$archive.sha256" "$disk_image.sha256")
[[ -s "$notes" && -s "$assets/$archive" && -s "$assets/$archive.sha256" && -s "$assets/appcast.xml" ]]

# The stable landing page includes copies of the current download assets.
# The signed feed still points at the immutable versioned release.
# This tag is a channel marker, not a version tag. It never becomes repo latest.
downloads="https://github.com/$repo/releases/download/$tag"
page="${page//\{version\}/$version}"
page="${page//\{dmg\}/$downloads/$disk_image}"
page="${page//\{zip\}/$downloads/$archive}"
page="${page//\{release\}/https://github.com/$repo/releases/tag/$tag}"
files=("$assets/$archive" "$assets/$archive.sha256" "$assets/$disk_image" "$assets/$disk_image.sha256" "$assets/appcast.xml" $guides)
python3 "$project_root/scripts/publish_channel.py" "$tag" "$channel" "$title $version" "$notes" "$page" "${files[@]}" \
    --marker "$assets/appcast.xml"
