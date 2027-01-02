#!/bin/zsh
# Run by sh or bash, it starts again under zsh, which the rest is written for.
[ -n "${ZSH_VERSION:-}" ] || exec zsh "$0" "$@"
# Tests, packages and uploads the phone app, from the Xcode project Tuist generates from Mobile/Project.swift.
#   run                        builds Noodle Dev and opens it on this Mac as an iPad app
#   test [ARGUMENT ...]        runs its tests on this Mac as an iPad app, and on CI on an iPhone simulator;
#                              arguments go to xcodebuild, as -only-testing:NoodleMobileTests/HubChatsTests
# Locally nothing boots a simulator: one is a whole iOS system at full priority, which on top of everything
# else open has run this Mac out of memory. Set MOBILE_SIMULATOR=1 to use one anyway.
#   package VERSION BUILD DIR  archives a release, exports Noodle-Mobile.ipa and its checksum into DIR and
#                              has App Store Connect validate it
#   package-keyboard BUILD DIR  internal TestFlight only. Reserve patch 641 in this minor version
#                              so the external group workflow never selects the keyboard trial.
#   upload IPA                 sends a packaged app to App Store Connect, where TestFlight picks it up
# package and upload sign in with the App Store Connect key in APPLE_API_KEY_PATH, APPLE_API_KEY_ID and
# APPLE_API_ISSUER_ID. The archive is signed for development and the export signs it again for
# distribution using Apple's cloud signing. An unsigned archive would lose the app's entitlements.
# A fresh runner can create a development identity during archive. Limit its lifetime to this build.
set -euo pipefail
project_root="${0:A:h:h}"
folder="$project_root/Mobile"
command="${1:?Usage: scripts/mobile.sh run | test [ARGUMENT ...] | package VERSION BUILD DIR | package-keyboard BUILD DIR | upload IPA}"
shift

# Never inherit a trial target in a regular package, even from an earlier local build.
export TUIST_KEYBOARD_TRIAL=false
if [[ "$command" == package-keyboard ]]; then
    export TUIST_KEYBOARD_TRIAL=true
fi

# Regenerating rewrites the project, which makes Xcode rebuild everything, so it happens only when the
# project description or the set of files changed.
generate() {
    local tuist stamp
    tuist="$(zsh "$project_root/scripts/install-tuist.sh")"
    stamp="$( { print -r -- "$tuist" "$TUIST_KEYBOARD_TRIAL"; cat "$folder/Project.swift" "$folder/Tuist.swift"
                (cd "$folder" && find Sources Tests Support | sort) } | shasum -a 256)"
    if [[ -d "$folder/NoodleMobile.xcworkspace" && -d "$folder/Derived/Sources" &&
          "$(cat "$folder/Derived/.generated" 2>/dev/null)" == "$stamp" ]]; then
        return
    fi
    (cd "$folder" && "$tuist" generate --no-open >&2)
    print -r -- "$stamp" > "$folder/Derived/.generated"
}

require_key() {
    : "${APPLE_API_KEY_PATH:?Missing App Store Connect key}"
    : "${APPLE_API_KEY_ID:?Missing App Store Connect key ID}"
    : "${APPLE_API_ISSUER_ID:?Missing App Store Connect issuer}"
}

# SwiftTerm generates a source file with a package plugin, which Xcode otherwise asks to trust, and compiles a Metal
# shader, whose toolchain CI's machines come without.
build() {
    [[ -z "${CI:-}" ]] || xcrun metal --version >/dev/null 2>&1 || xcodebuild -downloadComponent MetalToolchain >&2
    zsh "$project_root/scripts/build-priority.sh" xcodebuild -skipPackagePluginValidation -skipMacroValidation "$@"
}

# Scope the keychain to packaging alone. Never change a developer's local signing setup.
if [[ "${GITHUB_ACTIONS:-}" == true && -z "${NOODLE_SIGNING_JOB:-}" &&
      ( "$command" == package || "$command" == package-keyboard ) ]]; then
    require_key
    exec python3 "$project_root/scripts/mobile-signing.py" "${0:A}" "$command" "$@"
fi

on_mac=(-destination 'platform=macOS,arch=arm64,variant=Designed for iPad' -allowProvisioningUpdates)
use_simulator() { [[ -n "${CI:-}${MOBILE_SIMULATOR:-}" ]]; }

# An iPhone simulator on the newest iOS, preferring one already running.
choose_simulator() {
    simulator="$(xcrun simctl list devices available --json | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
phones = [d for runtime, found in sorted(devices.items(), reverse=True) if ".iOS-" in runtime
          for d in found if d["name"].startswith("iPhone")]
print(next((d["udid"] for d in phones if d["state"] == "Booted"), phones[0]["udid"] if phones else ""))')"
    [[ -n "$simulator" ]] || { print -u2 "No iPhone simulator is installed; run: xcodebuild -downloadPlatform iOS"; exit 1; }
}

# Ends a command that hangs, as macOS has no timeout of its own.
limited() { perl -e 'alarm shift; exec @ARGV or exit 127' "$@"; }

# A simulator's first start keeps a CI Mac busy for minutes after it says it is ready, with a load in the hundreds, and
# tests meanwhile stand still or time out. Waits for that to pass, but only so long: then they try all the same.
calm() {
    local cores load waited=0
    cores="$(sysctl -n hw.ncpu)"
    while load=${${=$(sysctl -n vm.loadavg)}[2]}; (( load >= cores * 2 && waited < 180 )); do
        sleep 5
        (( waited += 5 ))
    done
    print "The simulator is up; load $load on $cores cores after waiting ${waited}s."
}

case "$command" in
    run)
        generate
        if ! use_simulator; then
            build -workspace "$folder/NoodleMobile.xcworkspace" -scheme NoodleMobile -configuration Debug \
                -derivedDataPath "$folder/Derived" "${on_mac[@]}" build
            # macOS opens an iPad app only inside a wrapper, laid out as the App Store installs one; the bare
            # app fails as "an incorrect executable format".
            wrapper="$folder/Derived/Build/Products/Noodle Mobile Dev.app"
            rm -rf "$wrapper"
            mkdir -p "$wrapper/Wrapper"
            ditto "$folder/Derived/Build/Products/Debug-iphoneos/NoodleMobile.app" "$wrapper/Wrapper/NoodleMobile.app"
            ln -s Wrapper/NoodleMobile.app "$wrapper/WrappedBundle"
            open "$wrapper"
            exit
        fi
        choose_simulator
        build -workspace "$folder/NoodleMobile.xcworkspace" -scheme NoodleMobile -configuration Debug \
            -derivedDataPath "$folder/Derived" -destination "id=$simulator" build
        xcrun simctl boot "$simulator" 2>/dev/null || true
        # Xcode 27 shows simulators in Device Hub; earlier versions have the Simulator app.
        open "devices://device/open?id=$simulator" 2>/dev/null ||
            open -b com.apple.iphonesimulator --args -CurrentDeviceUDID "$simulator" 2>/dev/null ||
            print -u2 "Neither Device Hub nor the Simulator app is installed, so the simulator runs without a window."
        xcrun simctl install "$simulator" "$folder/Derived/Build/Products/Debug-iphonesimulator/NoodleMobile.app"
        xcrun simctl launch --terminate-running-process "$simulator" com.pdparchitect.noodle.mobile.local
        ;;
    test)
        # Started first, it is through with its first start by the time the app is compiled.
        if [[ -n "${CI:-}" ]]; then
            choose_simulator
            xcrun simctl boot "$simulator" 2>/dev/null || true
        fi
        generate
        if ! use_simulator; then
            build -workspace "$folder/NoodleMobile.xcworkspace" -scheme NoodleMobile -configuration Debug \
                -derivedDataPath "$folder/Derived" "${on_mac[@]}" -parallel-testing-enabled NO \
                -collect-test-diagnostics never "$@" test
            exit
        fi
        [[ -n "${CI:-}" ]] || choose_simulator
        # One simulator rather than clones of it, except on CI.
        parallel=()
        [[ -n "${CI:-}" ]] || parallel=(-parallel-testing-enabled NO)
        # The simulator runs at full priority whatever the build's, so one the tests booted is shut down after them.
        # Shutting down can leave its processes running on their own, so those go too.
        if [[ -z "${CI:-}" ]] && ! xcrun simctl list devices booted | grep -q "$simulator"; then
            trap 'xcrun simctl shutdown "$simulator" 2>/dev/null || true
                  for pid in $(pgrep -f "simruntime/Contents/Resources/RuntimeRoot"); do
                      ps -E -p "$pid" -o command= 2>/dev/null | grep -q "SIMULATOR_UDID=$simulator" && kill -9 "$pid" 2>/dev/null
                  done; true' EXIT
        fi
        # Some runs take three times as long and time out. On CI, note what keeps the Mac and the app busy meanwhile.
        if [[ -n "${CI:-}" ]]; then
            mkdir -p "$folder/Derived/Samples"
            ( while sleep 20; do
                  pid="$(pgrep -xn NoodleMobile)" || continue
                  print "Busy at $(date +%T), $(uptime | sed 's/.*load/load/')"
                  ps -Aro %cpu,comm | head -6
                  limited 15 sample "$pid" 1 -file "$folder/Derived/Samples/$(date +%H%M%S).txt" >/dev/null 2>&1 || true
              done ) &
            watcher=$!
            trap 'kill "$watcher" 2>/dev/null || true' EXIT
        fi
        arguments=(-workspace "$folder/NoodleMobile.xcworkspace" -scheme NoodleMobile -configuration Debug
                   -derivedDataPath "$folder/Derived" -destination "id=$simulator" "${parallel[@]}")
        action=test
        # A failure leaves by name: one that ends the script from inside build would skip what the traps clean up.
        if [[ -n "${CI:-}" ]]; then
            build "${arguments[@]}" "$@" build-for-testing || exit $?
            limited 300 xcrun simctl bootstatus "$simulator" || true
            calm
            action=test-without-building
        fi
        build "${arguments[@]}" -retry-tests-on-failure -test-iterations 2 -collect-test-diagnostics never "$@" "$action" || exit $?
        ;;
    package|package-keyboard)
        current="$(tr -d '[:space:]' < "$folder/VERSION")"
        export_plist="$folder/Support/ExportOptions.plist"
        if [[ "$command" == package-keyboard ]]; then
            version="${current%.*}.641"
            [[ "$version" != "$current" ]] || { print -u2 "Trial version collides with Mobile/VERSION."; exit 1; }
            build="${1:?Missing build number}" output="${2:?Missing output folder}"
            trial_options="$(mktemp)"
            trap 'rm -f "$trial_options"' EXIT
            plutil -insert testFlightInternalTestingOnly -bool YES -o "$trial_options" "$export_plist"
            export_plist="$trial_options"
        else
            version="${1:?Missing version}" build="${2:?Missing build number}" output="${3:?Missing output folder}"
            [[ "$current" == "$version" ]] || { print -u2 "Mobile/VERSION is not $version."; exit 1; }
        fi
        require_key
        generate
        archive="$folder/Derived/NoodleMobile.xcarchive"
        rm -rf "$archive" "$output"
        build -workspace "$folder/NoodleMobile.xcworkspace" -scheme NoodleMobile -configuration Release \
            -derivedDataPath "$folder/Derived" -destination 'generic/platform=iOS' -archivePath "$archive" \
            MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" -allowProvisioningUpdates \
            -authenticationKeyPath "$APPLE_API_KEY_PATH" -authenticationKeyID "$APPLE_API_KEY_ID" \
            -authenticationKeyIssuerID "$APPLE_API_ISSUER_ID" archive
        xcodebuild -exportArchive -archivePath "$archive" -exportPath "$output" \
            -exportOptionsPlist "$export_plist" -allowProvisioningUpdates \
            -authenticationKeyPath "$APPLE_API_KEY_PATH" -authenticationKeyID "$APPLE_API_KEY_ID" \
            -authenticationKeyIssuerID "$APPLE_API_ISSUER_ID"
        ipa=("$output"/*.ipa)
        (( ${#ipa} == 1 )) || { print -u2 "Expected one exported app in $output."; exit 1; }
        mv "$ipa[1]" "$output/Noodle-Mobile.ipa"
        # Without its entitlements the phone quietly never hears of unread replies, so an export that
        # drops them fails here. App Store builds push in production.
        unpacked="$(mktemp -d)"
        ditto -x -k "$output/Noodle-Mobile.ipa" "$unpacked"
        app=("$unpacked"/Payload/*.app)
        keyboard="$app[1]/PlugIns/NoodleMobileKeyboard.appex"
        if [[ "$command" == package-keyboard ]]; then
            [[ -d "$keyboard" ]] || { print -u2 "Missing trial keyboard."; exit 1; }
            for bundle in "$app[1]" "$keyboard"; do
                [[ "$(plutil -extract CFBundleShortVersionString raw "$bundle/Info.plist")" == "$version" ]] ||
                    { print -u2 "Wrong trial version in $bundle."; exit 1; }
            done
            codesign --verify --strict "$keyboard"
        elif [[ -e "$keyboard" ]]; then
            print -u2 "Unexpected trial keyboard in the regular app."
            exit 1
        fi
        codesign -d --entitlements :- "$app[1]" > "$unpacked/app.plist" 2>/dev/null
        codesign -d --entitlements :- "$app[1]/PlugIns/NoodleMobileNotifications.appex" > "$unpacked/notifications.plist" 2>/dev/null
        codesign -d --entitlements :- "$app[1]/PlugIns/NoodleMobileShare.appex" > "$unpacked/share.plist" 2>/dev/null
        codesign -d --entitlements :- "$app[1]/PlugIns/NoodleMobileWidgets.appex" > "$unpacked/widgets.plist" 2>/dev/null
        python3 - "$folder/Support" "$unpacked" <<'PY'
import plistlib, sys
support, unpacked = sys.argv[1:3]
def fill(value):
    if isinstance(value, str):
        return value.replace('$(MOBILE_APP_BUNDLE_ID)', 'com.pdparchitect.noodle.mobile').replace('$(MOBILE_CLOUDKIT_ENVIRONMENT)', 'Production')
    if isinstance(value, list): return [fill(item) for item in value]
    return value
for claimed_file, signed_file in [('NoodleMobile', 'app'), ('NoodleMobileNotifications', 'notifications'), ('NoodleMobileShare', 'share'),
                                  ('NoodleMobileWidgets', 'widgets')]:
    claimed = {key: fill(value) for key, value in plistlib.load(open(f'{support}/{claimed_file}.entitlements', 'rb')).items()}
    signed = plistlib.load(open(f'{unpacked}/{signed_file}.plist', 'rb'))
    if 'aps-environment' in claimed: claimed['aps-environment'] = 'production'
    missing = [key for key, value in claimed.items() if signed.get(key) != value]
    if missing:
        sys.exit(f'The exported {claimed_file} lacks {", ".join(missing)} of Mobile/Support/{claimed_file}.entitlements:\n{signed}')
PY
        rm -rf "$unpacked"
        # App Store Connect's own checks, so a rejected app fails before its version is tagged.
        xcrun altool --validate-app -f "$output/Noodle-Mobile.ipa" -t ios --api-key "$APPLE_API_KEY_ID" \
            --api-issuer "$APPLE_API_ISSUER_ID" --p8-file-path "$APPLE_API_KEY_PATH"
        (cd "$output" && shasum -a 256 Noodle-Mobile.ipa > Noodle-Mobile.ipa.sha256)
        print "$output/Noodle-Mobile.ipa"
        ;;
    upload)
        ipa="${1:?Missing app}"
        (cd "${ipa:h}" && shasum -a 256 -c "${ipa:t}.sha256")
        require_key
        xcrun altool --upload-app -f "$ipa" -t ios --api-key "$APPLE_API_KEY_ID" \
            --api-issuer "$APPLE_API_ISSUER_ID" --p8-file-path "$APPLE_API_KEY_PATH"
        ;;
    *)
        print -u2 "Unknown command: $command"
        exit 1
        ;;
esac
