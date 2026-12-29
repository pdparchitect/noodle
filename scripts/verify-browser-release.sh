#!/bin/zsh
set -euo pipefail
project_root="${0:A:h:h}"
app="${1:?Pass the Browser app bundle}"
codesign --verify --deep --strict "$app"
zsh "$project_root/scripts/verify-updater.sh" "$app"
# A development bundle carries development hooks; a production bundle must not.
if [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" == com.pdparchitect.noodle.browser ]]; then
    zsh "$project_root/scripts/verify-launch-hooks.sh" "$app"
fi
cmp "$project_root/Browser/Support/AppSymbol.svg" "$app/Contents/Resources/AppSymbol.svg"
entitlements="$(mktemp /tmp/noodle-browser-entitlements.XXXXXX)"
trap 'rm -f "$entitlements"' EXIT
codesign -d --entitlements :- "$app" > "$entitlements" 2>/dev/null
python3 - "$app" "$entitlements" "$project_root/Browser/VERSION" "$project_root" <<'PY'
import pathlib, plistlib, sys, subprocess, re
app=pathlib.Path(sys.argv[1])
info=plistlib.loads((app/'Contents/Info.plist').read_bytes())
entitlements=plistlib.loads(pathlib.Path(sys.argv[2]).read_bytes())
identifier=info['CFBundleIdentifier']
assert identifier in ('com.pdparchitect.noodle.browser','com.pdparchitect.noodle.browser.local')
assert info['CFBundleShortVersionString']==pathlib.Path(sys.argv[3]).read_text().strip()
assert info['CFBundleVersion']==info['CFBundleShortVersionString']
assert info['LSMinimumSystemVersion']=='26.0'
build_version=subprocess.check_output(['xcrun','vtool','-show-build',str(app/'Contents/MacOS/NoodleBrowser')],text=True)
assert re.search(r'\bminos 26\.0\b', build_version), 'Browser must match the suite deployment target'
sdk=re.search(r'\bsdk (\d+)\.', build_version)
assert sdk and int(sdk.group(1))>=26, 'Legacy SDK metadata disables the suite native sidebar and toolbar'
expected={'com.apple.security.app-sandbox':True, 'com.apple.security.network.client':True,
 'com.apple.security.files.user-selected.read-write':True,
 'com.apple.security.application-groups':[info['NoodleBrowserGroup'],info['NoodleBrowserExternalGroup']],
 'com.apple.security.temporary-exception.mach-lookup.global-name':[identifier+'-spks',identifier+'-spki'],
 # Read-only, and only the folder holding system wallpapers the user has downloaded.
 'com.apple.security.temporary-exception.files.home-relative-path.read-only':['/Library/Application Support/com.apple.mobileAssetDesktop/','/Library/Application Support/com.apple.wallpaper/aerials/']}
assert entitlements==expected, 'Unexpected Browser entitlements'
suffix='.local' if identifier.endswith('.local') else ''
assert info['NoodleBrowserGroup']==info['NoodleSigningTeam']+'.com.pdparchitect.noodle.browsers'+suffix
# The external socket's group belongs to the app and its command-line tool alone: Noodle and the Hub must not hold it.
assert info['NoodleBrowserExternalGroup']==info['NoodleSigningTeam']+'.com.pdparchitect.noodle.external-browsers'+suffix
tool=app/'Contents/MacOS/noodle-browser'
subprocess.run(['codesign','--verify','--strict',str(tool)],check=True)
signature=subprocess.run(['codesign','-dv','--verbose=4',str(tool)],capture_output=True,text=True,check=True).stderr
assert 'Identifier='+identifier+'.cli\n' in signature and 'TeamIdentifier='+info['NoodleSigningTeam'] in signature and 'runtime' in signature
tool_entitlements=plistlib.loads(subprocess.run(['codesign','-d','--entitlements',':-',str(tool)],capture_output=True,check=True).stdout)
assert tool_entitlements=={'com.apple.security.application-groups':[info['NoodleBrowserExternalGroup']]}, 'Unexpected noodle-browser entitlements'
for other in [pathlib.Path(sys.argv[4])/'Support/Noodle.entitlements', pathlib.Path(sys.argv[4])/'Hub/Support/Hub.entitlements']:
 assert 'external-browsers' not in other.read_text(), f'{other} must not hold the external tools group'
assert info['CFBundleURLTypes'][0]['CFBundleURLSchemes']==['noodlebrowser-dev' if suffix else 'noodlebrowser']
# Browsers are shared as links; the app opens no documents.
assert 'CFBundleDocumentTypes' not in info and 'UTExportedTypeDeclarations' not in info
assert (app/'Contents/Resources/Browser.icns').stat().st_size>0
assert info['SUFeedURL']=='https://github.com/pdparchitect/noodle/releases/download/browser-latest/appcast.xml'
assert info['SUPublicEDKey']=='1ZT5NrPiDPaQ54iHGSI1a9JIn6kTrmjQvzZRBA9f/sk='
assert info['SURequireSignedFeed'] and info['SUVerifyUpdateBeforeExtraction']
assert info['SUEnableInstallerLauncherService'] and info['SUAllowsAutomaticUpdates']
assert not info['SUAutomaticallyUpdate'] and not info['SUSendProfileInfo']
if suffix: assert not info['NoodleUpdatesEnabled']
sparkle=app/'Contents/Frameworks/Sparkle.framework'
assert (app/'Contents/Resources/Sparkle-LICENSE.txt').is_file()
assert not (sparkle/'Versions/B/XPCServices/Downloader.xpc').exists()
for path in ['Versions/B/XPCServices/Installer.xpc','Versions/B/Autoupdate','Versions/B/Updater.app','.']:
 subprocess.run(['codesign','--verify','--strict',str(sparkle/path)],check=True)
 signature=subprocess.run(['codesign','-dv','--verbose=4',str(sparkle/path)],capture_output=True,text=True,check=True).stderr
 assert 'TeamIdentifier='+info['NoodleSigningTeam'] in signature
 assert 'runtime' in signature
rpaths=subprocess.check_output(['otool','-l',str(app/'Contents/MacOS/NoodleBrowser')],text=True)
assert '@executable_path/../Frameworks' in rpaths
assert '/artifacts/' not in rpaths and '/Toolchains/' not in rpaths

resources=app/'Contents/Resources/BrowserProtocol_BrowserService.bundle'
assert any((resources/path).is_file() for path in ('Resources/Inspect.js','Contents/Resources/Resources/Inspect.js'))
assert any((resources/path).is_file() for path in ('Resources/PointerTarget.js','Contents/Resources/Resources/PointerTarget.js'))
assert any((resources/path).is_file() for path in ('Resources/WebMCP.js','Contents/Resources/Resources/WebMCP.js'))
signature=subprocess.run(['codesign','-dv','--verbose=4',str(app)],capture_output=True,text=True,check=True).stderr
assert 'runtime' in signature
for line in subprocess.check_output(['otool','-L',str(app/'Contents/MacOS/NoodleBrowser')],text=True).splitlines()[1:]:
 dependency=line.strip().split(' ')[0]
 assert dependency.startswith(('/System/Library/','/usr/lib/','@rpath/','@executable_path/')), dependency
print('Browser signature, sandbox, app group, channel, icon, resources, signed Sparkle installer boundary and framework links verified')
PY
