#!/bin/zsh
# Builds an incubator app from its Tuist project and prints the path to the signed app.
# The app's build entry point names its environment settings and passes any extra Xcode settings.
set -euo pipefail
app="${1:?Pass the app name}"
shift
project_root="${0:A:h:h}"
app_root="$project_root/Incubator/$app"
app_key="${(U)app}"
container_setting="${app_key}_DATA_CONTAINER"
instance_id_setting="${app_key}_INSTANCE_BUNDLE_ID"
instance_name_setting="${app_key}_INSTANCE_NAME"
lock_setting="${app_key}_BUILD_LOCKED"
# Every build shares one project, build folder and app, so one started while another runs waits for it rather than
# failing on the build's locked database.
if [[ -z "${(P)lock_setting:-}" ]]; then
    mkdir -p "$project_root/.build"
    exec env "$lock_setting=1" lockf -k "$project_root/.build/${(L)app}-build.lock" zsh "$0" "$app" "$@"
fi
case "${(P)container_setting:-development}" in
    development) configuration=Debug; app_name="$app Dev" ;;
    production) configuration=Release; app_name="$app" ;;
    *) print -u2 "$container_setting must be development or production."; exit 1 ;;
esac
destination_directory="$project_root/.build"
instance_id="${(P)instance_id_setting:-}"
typeset -a instance_settings=()
if [[ -n "$instance_id" ]]; then
    [[ "$configuration" == Debug ]] || { print -u2 "A $app instance requires $container_setting=development."; exit 1; }
    [[ "$instance_id" =~ '^[a-z][a-z0-9-]*(\.[a-z0-9][a-z0-9-]*)+$' ]] || {
        print -u2 "$instance_id_setting must be a lowercase reverse-DNS identifier."; exit 1
    }
    case "$instance_id" in
        com.pdparchitect.(noodle|pion|rook)|com.pdparchitect.(noodle|pion|rook).*)
            print -u2 "$instance_id_setting must be distinct from the built-in app identifiers."; exit 1 ;;
    esac
    app_name="${(P)instance_name_setting:-$app ($instance_id)}"
    [[ "$app_name" != */* && "$app_name" != *:* && "$app_name" != *[[:cntrl:]]* ]] || {
        print -u2 "$instance_name_setting must be a valid app name."; exit 1
    }
    destination_directory="$destination_directory/${app}Instances/$instance_id"
    instance_settings=("${app_key}_APP_BUNDLE_ID=$instance_id" "${app_key}_APP_NAME=$app_name" "${app_key}_URL_SCHEME=$instance_id.mcp")
fi
tuist="$(zsh "$project_root/scripts/install-tuist.sh")"
(cd "$app_root" && "$tuist" generate --no-open >&2)
# Not Derived: that is Tuist's, and generating empties it.
derived_data="$project_root/.build/DerivedData/$app"
zsh "$project_root/scripts/build-priority.sh" xcodebuild -workspace "$app_root/$app.xcworkspace" -scheme "$app" \
    -configuration "$configuration" -derivedDataPath "$derived_data" -destination 'platform=macOS' \
    -allowProvisioningUpdates ARCHS=arm64 -skipPackagePluginValidation -skipMacroValidation "$@" "${instance_settings[@]}" build >&2
built="$derived_data/Build/Products/$configuration/$app_name.app"
destination="$destination_directory/$app_name.app"
# Copied beside it and swapped in, so the previous build stays whole until the new one is.
incoming="$destination.incoming" outgoing="$destination.outgoing"
[[ -n "$app_name" && -d "$built" ]] || { print -u2 "xcodebuild made no $built."; exit 1; }
if [[ -n "$instance_id" && "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$built/Contents/Info.plist")" != "$instance_id" ]]; then
    print -u2 "xcodebuild did not give $built the bundle identifier $instance_id."
    exit 1
fi
mkdir -p "$destination_directory"
rm -rf -- "$incoming" "$outgoing"
ditto "$built" "$incoming"
codesign --verify --deep --strict "$incoming"
[[ ! -e "$destination" ]] || mv "$destination" "$outgoing"
mv "$incoming" "$destination"
rm -rf -- "$outgoing"
print "$destination"
