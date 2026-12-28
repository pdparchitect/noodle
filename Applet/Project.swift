// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import ProjectDescription

// Noodle Applet as an Xcode project. The code stays in Swift packages; this describes the app bundle
// they are assembled into. Debug is Noodle Applet Dev, Release is Noodle Applet.
let version = (try? String(contentsOfFile: "VERSION", encoding: .utf8))?
    .trimmingCharacters(in: .whitespacesAndNewlines) ?? "0.0.0"

/// Every signed target uses the same identity, hardened.
let signing: SettingsDictionary = [
    "CODE_SIGN_STYLE": "Automatic",
    "CODE_SIGN_IDENTITY": "Apple Development",
    "ENABLE_HARDENED_RUNTIME": "YES",
]

/// A development build's bundled examples use the development document extension.
let renameExamples: TargetScript = .post(script: """
    set -euo pipefail
    if [ "$APPLET_DOCUMENT_EXTENSION" != noodlet ]; then
        for example in "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Resources/Examples"/*.noodlet; do
            if [ -e "$example" ]; then mv "$example" "${example%.noodlet}.$APPLET_DOCUMENT_EXTENSION"; fi
        done
    fi
    """, name: "Rename Examples", basedOnDependencyAnalysis: false)

/// The app already has outbound network access, so Sparkle's separate downloader goes. Removing it
/// changes the framework, so it is signed again, inside out.
let trimSparkle: TargetScript = .post(script: """
    set -euo pipefail
    sparkle="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH/Sparkle.framework"
    rm -rf "$sparkle/Versions/B/XPCServices/Downloader.xpc"
    for component in "$sparkle/Versions/B/XPCServices/Installer.xpc" "$sparkle/Versions/B/Autoupdate" \\
                     "$sparkle/Versions/B/Updater.app" "$sparkle"; do
        codesign --force --options runtime "$APPLET_CODESIGN_TIMESTAMP" --sign "$EXPANDED_CODE_SIGN_IDENTITY" "$component"
    done
    # Package checkouts sit beside Build/ in derived data, which archives nest deeper.
    packages="$BUILD_DIR"
    while [ ! -d "$packages/SourcePackages" ]; do
        [ "$packages" != / ] || { echo "error: no Swift package checkouts above $BUILD_DIR" >&2; exit 1; }
        packages="$(dirname "$packages")"
    done
    cp -f "$packages/SourcePackages/checkouts/Sparkle/LICENSE" \\
       "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Sparkle-LICENSE.txt"
    """, name: "Trim Sparkle", basedOnDependencyAnalysis: false)

/// The blank app a noodlet's own app is made from. It is built unsigned and signed here, where it ships.
let embedNoodletApp: TargetScript = .post(script: """
    set -euo pipefail
    helpers="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers"
    rm -rf "$helpers"
    mkdir -p "$helpers"
    ditto "$BUILT_PRODUCTS_DIR/NoodletApp.app" "$helpers/NoodletApp.app"
    codesign --force --options runtime "$APPLET_CODESIGN_TIMESTAMP" --sign "$EXPANDED_CODE_SIGN_IDENTITY" "$helpers/NoodletApp.app"
    """, name: "Embed Noodlet App", basedOnDependencyAnalysis: false)

let project = Project(
    name: "NoodleApplet",
    packages: [
        .local(path: "."),
        .local(path: "Protocol"),
        .local(path: "../Shared/SettingsUI"),
        .local(path: "../Shared/LaunchChecks"),
        .local(path: "../Shared/Wallpaper"),
        .local(path: "../Shared/Product"),
        .remote(url: "https://github.com/sparkle-project/Sparkle", requirement: .exact("2.9.4")),
    ],
    settings: .settings(
        base: [
            "DEVELOPMENT_TEAM": "S8VNVK39LH",
            "MACOSX_DEPLOYMENT_TARGET": "15.0",
            // Releases ship for Apple silicon only.
            "ARCHS": "arm64",
            "SWIFT_VERSION": "5",
            "MARKETING_VERSION": .string(version),
            "CURRENT_PROJECT_VERSION": .string(version),
            // The helper phases sign without a timestamp; public releases pass APPLET_CODESIGN_TIMESTAMP=--timestamp.
            "APPLET_CODESIGN_TIMESTAMP": "--timestamp=none",
        ],
        configurations: [
            .debug(name: "Debug", settings: [
                "APPLET_APP_BUNDLE_ID": "com.pdparchitect.noodle.applet.local",
                "APPLET_APP_NAME": "Noodle Applet Dev",
                "APPLET_GROUP_SUFFIX": "com.pdparchitect.noodle.applets.local",
                "APPLET_NOODLE_BUNDLE_ID": "com.pdparchitect.noodle.local",
                "APPLET_HUB_BUNDLE_ID": "com.pdparchitect.noodle.hub.local",
                "APPLET_DOCUMENT_EXTENSION": "noodlet-dev",
                "APPLET_DOCUMENT_TYPE_NAME": "Noodlet Dev",
            ]),
            .release(name: "Release", settings: [
                "APPLET_APP_BUNDLE_ID": "com.pdparchitect.noodle.applet",
                "APPLET_APP_NAME": "Noodle Applet",
                "APPLET_GROUP_SUFFIX": "com.pdparchitect.noodle.applets",
                "APPLET_NOODLE_BUNDLE_ID": "com.pdparchitect.noodle",
                "APPLET_HUB_BUNDLE_ID": "com.pdparchitect.noodle.hub",
                "APPLET_DOCUMENT_EXTENSION": "noodlet",
                "APPLET_DOCUMENT_TYPE_NAME": "Noodlet",
                // Signing adds get-task-allow for the debugger; a release carries only its own entitlements.
                "CODE_SIGN_INJECT_BASE_ENTITLEMENTS": "NO",
            ]),
        ]
    ),
    targets: [
        .target(
            name: "NoodleApplet",
            destinations: .macOS,
            product: .app,
            productName: "NoodleApplet",
            bundleId: "com.pdparchitect.noodle.applet",
            deploymentTargets: .macOS("15.0"),
            infoPlist: .file(path: "Support/Info.plist"),
            // The Resources folder holds the noodlet bridge scripts and examples.
            sources: .sourceFilesList(globs: [
                .glob("Sources/NoodleApplet/**", excluding: ["Sources/NoodleApplet/Resources/**"]),
            ]),
            resources: [
                .folderReference(path: "Sources/NoodleApplet/Resources"),
                "Support/Assets.xcassets",
                "Support/AppSymbol.svg",
            ],
            entitlements: .file(path: "Support/Applet.entitlements"),
            scripts: [renameExamples, embedNoodletApp, trimSparkle],
            dependencies: [
                .package(product: "AppletCore"),
                .package(product: "AppletBridge"),
                .package(product: "NoodletRuntime"),
                .package(product: "NoodleSettingsUI"),
                .package(product: "NoodleLaunchChecks"),
                .package(product: "NoodleWallpaper"),
                .package(product: "Sparkle"),
                .package(product: "ProductIdentity"),
                .target(name: "NoodletPreview"),
                .target(name: "NoodletAppMaker"),
                .target(name: "NoodletApp"),
            ],
            settings: .settings(
                base: signing.merging([
                    "PRODUCT_BUNDLE_IDENTIFIER": "$(APPLET_APP_BUNDLE_ID)",
                    "PRODUCT_NAME": "$(APPLET_APP_NAME)",
                    "EXECUTABLE_NAME": "NoodleApplet",
                    "ASSETCATALOG_COMPILER_APPICON_NAME": "AppletIcon",
                    // Embed Helpers writes into the app bundle.
                    "ENABLE_USER_SCRIPT_SANDBOXING": "NO",
                    // Updates stay off unless a public release passes
                    // INFOPLIST_PREPROCESSOR_DEFINITIONS=APPLET_UPDATES_ENABLED=true.
                    "INFOPLIST_PREPROCESS": "YES",
                    "INFOPLIST_PREPROCESSOR_DEFINITIONS": "APPLET_UPDATES_ENABLED=false",
                    // Traditional mode keeps the "//" in URLs instead of reading it as a comment.
                    "INFOPLIST_OTHER_PREPROCESSOR_FLAGS": "-traditional",
                ]) { $1 },
                configurations: [
                    .debug(name: "Debug", settings: ["SWIFT_ACTIVE_COMPILATION_CONDITIONS": "$(inherited) DEBUG NOODLE_DEV_HOOKS"]),
                    .release(name: "Release"),
                ]
            )
        ),
        // Quick Look previews of noodlet documents, sandboxed and sharing Applet's group.
        .target(
            name: "NoodletPreview",
            destinations: .macOS,
            product: .appExtension,
            bundleId: "com.pdparchitect.noodle.applet.preview",
            deploymentTargets: .macOS("15.0"),
            infoPlist: .file(path: "Support/Preview-Info.plist"),
            sources: ["Sources/NoodletPreview/**"],
            entitlements: .file(path: "Support/Preview.entitlements"),
            dependencies: [.package(product: "AppletCore"), .package(product: "AppletBridge")],
            settings: .settings(base: signing.merging([
                "PRODUCT_BUNDLE_IDENTIFIER": "$(APPLET_APP_BUNDLE_ID).preview",
                "PRODUCT_NAME": "NoodletPreview",
            ]) { $1 })
        ),
        // Makes noodlets' own apps. It accepts Applet alone, and Applet accepts it alone.
        .target(
            name: "NoodletAppMaker",
            destinations: .macOS,
            product: .xpc,
            bundleId: "com.pdparchitect.noodle.applet.app-maker",
            deploymentTargets: .macOS("15.0"),
            infoPlist: .file(path: "Support/AppMaker-Info.plist"),
            sources: ["Sources/NoodletAppMaker/**"],
            dependencies: [.package(product: "AppletCore"), .package(product: "AppletBridge")],
            settings: .settings(base: signing.merging([
                "PRODUCT_BUNDLE_IDENTIFIER": "$(APPLET_APP_BUNDLE_ID).app-maker",
                "PRODUCT_NAME": "NoodletAppMaker",
            ]) { $1 })
        ),
        .target(
            name: "NoodletApp",
            destinations: .macOS,
            product: .app,
            bundleId: "com.pdparchitect.noodle.applet.noodlet",
            deploymentTargets: .macOS("15.0"),
            infoPlist: .file(path: "Support/NoodletApp-Info.plist"),
            sources: ["Sources/NoodletApp/**"],
            dependencies: [.package(product: "AppletBridge"), .package(product: "NoodletRuntime")],
            settings: .settings(base: [
                "PRODUCT_BUNDLE_IDENTIFIER": "$(APPLET_APP_BUNDLE_ID).noodlet",
                "PRODUCT_NAME": "NoodletApp",
                "CODE_SIGNING_ALLOWED": "NO",
                // Signing covers only the executable; a separate debug dylib would not load.
                "ENABLE_DEBUG_DYLIB": "NO",
            ])
        ),
    ]
)
