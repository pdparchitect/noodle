#!/bin/zsh
set -euo pipefail
project_root="${0:A:h:h}"
app="${1:?Pass the Applet app bundle}"
info="$app/Contents/Info.plist"
bundle="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$info")"
[[ "$bundle" == com.pdparchitect.noodle.applet || "$bundle" == com.pdparchitect.noodle.applet.local ]]
codesign --verify --deep --strict "$app"
cmp "$project_root/Applet/Support/AppSymbol.svg" "$app/Contents/Resources/AppSymbol.svg"
zsh "$project_root/scripts/verify-updater.sh" "$app"
# A development bundle carries development hooks; a production bundle must not.
if [[ "$bundle" == com.pdparchitect.noodle.applet ]]; then zsh "$project_root/scripts/verify-launch-hooks.sh" "$app"; fi
entitlements="$(mktemp /tmp/applet-entitlements.XXXXXX)"
preview_entitlements="$(mktemp /tmp/applet-preview-entitlements.XXXXXX)"
trap 'rm -f "$entitlements" "$preview_entitlements"' EXIT
preview="$app/Contents/PlugIns/NoodletPreview.appex"
codesign --verify --strict "$preview"
codesign -d --entitlements :- "$preview" > "$preview_entitlements" 2>/dev/null
codesign -d --entitlements :- "$app" > "$entitlements" 2>/dev/null
swift "$project_root/Applet/Tests/VerifyRelease.swift" "$info" "$entitlements" "$project_root/Applet/VERSION" "$preview/Contents/Info.plist" "$preview_entitlements"

# The helper outside the sandbox, and the blank app it makes noodlets' apps from: signed by the same team as
# Applet, hardened, with no entitlements of their own in a release.
team="$(/usr/libexec/PlistBuddy -c 'Print :NoodleSigningTeam' "$info")"
maker="$app/Contents/XPCServices/NoodletAppMaker.xpc"
blank="$app/Contents/Helpers/NoodletApp.app"
for part in "$maker=$bundle.app-maker" "$blank=$bundle.noodlet"; do
    code="${part%%=*}" identifier="${part#*=}"
    codesign --verify --strict -R="anchor apple generic and identifier \"$identifier\" and certificate leaf[subject.OU] = \"$team\"" "$code"
    codesign -dv "$code" 2>&1 | grep 'flags=.*runtime' >/dev/null || { print -u2 "$code is not hardened."; exit 1; }
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :NoodleSigningTeam' "$code/Contents/Info.plist")" == "$team" ]]
    if [[ "$bundle" == com.pdparchitect.noodle.applet && -n "$(codesign -d --entitlements - --xml "$code" 2>/dev/null)" ]]; then
        print -u2 "Unexpected entitlements: $code"; exit 1
    fi
done
[[ "$(ls "$app/Contents/XPCServices")" == NoodletAppMaker.xpc && "$(ls "$app/Contents/Helpers")" == NoodletApp.app ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :NoodleAppletGroup' "$blank/Contents/Info.plist")" == "$(/usr/libexec/PlistBuddy -c 'Print :NoodleAppletGroup' "$info")" ]]
[[ -d "$blank/Contents/Resources/AppletProtocol_NoodletWeb.bundle" ]]
print "Noodlet app maker and blank app verified"
