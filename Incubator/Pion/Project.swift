// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import ProjectDescription

// Pion as an Xcode project. Pion is its own app on Noodle's core and runtime; besides the shared
// packages it compiles a few self-contained files straight from Noodle's app, the composer, dictation and
// the transcript's scrolling, as Noodle Hub compiles the Agent Host. Debug is Pion Dev, Release is Pion.
let version = (try? String(contentsOfFile: "VERSION", encoding: .utf8))?
    .trimmingCharacters(in: .whitespacesAndNewlines) ?? "0.0.0"

// PR builds need the same sources and dependencies, without app assets or packaging scripts.
let compileOnly = Environment.compileOnly.getBoolean(default: false)

/// Every signed target uses the same identity, hardened, as the Agent Host requires.
let signing: SettingsDictionary = [
    "CODE_SIGN_STYLE": "Automatic",
    "CODE_SIGN_IDENTITY": "Apple Development",
    "ENABLE_HARDENED_RUNTIME": "YES",
]

/// As Noodle's: helpers and the Apple harness's resource bundles go into Contents/Helpers, signed there.
let embedHelpers: TargetScript = .post(script: """
    set -euo pipefail
    helpers="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers"
    rm -rf "$helpers"
    mkdir -p "$helpers"
    sign() { codesign --force --options runtime "$PION_CODESIGN_TIMESTAMP" --sign "$EXPANDED_CODE_SIGN_IDENTITY" "$@"; }
    install_name_tool -delete_rpath "$BUILT_PRODUCTS_DIR/PackageFrameworks" "$TARGET_BUILD_DIR/$EXECUTABLE_PATH" 2>/dev/null || true
    for tool in messenger NoodleAppleAgent; do
        ditto "$BUILT_PRODUCTS_DIR/$tool" "$helpers/$tool"
    done
    sign "$helpers/messenger"
    sign --identifier "$PRODUCT_BUNDLE_IDENTIFIER.apple-agent" "$helpers/NoodleAppleAgent"
    # The login agent that opens Pion again when something other than quitting ends it. Pion is sandboxed, so it must be too.
    support="$SRCROOT/Support" keeper="$PRODUCT_BUNDLE_IDENTIFIER.keeper"
    agents="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Library/LaunchAgents"
    fill() { sed -e "s/@APP@/$PRODUCT_BUNDLE_IDENTIFIER/g" -e "s/@TEAM@/$DEVELOPMENT_TEAM/g" "$1"; }
    rm -rf "$agents"
    mkdir -p "$agents" "$DERIVED_FILE_DIR"
    fill "$support/PionKeeper-LaunchAgent.plist" > "$agents/$keeper.plist"
    fill "$support/PionKeeper.entitlements" > "$DERIVED_FILE_DIR/PionKeeper.entitlements"
    ditto "$BUILT_PRODUCTS_DIR/PionKeeper" "$helpers/PionKeeper"
    sign --identifier "$keeper" --entitlements "$DERIVED_FILE_DIR/PionKeeper.entitlements" "$helpers/PionKeeper"
    for bundle in mlx-swift_Cmlx swift-transformers_Hub swift-crypto_Crypto; do
        if [ -d "$BUILT_PRODUCTS_DIR/$bundle.bundle" ]; then
            ditto "$BUILT_PRODUCTS_DIR/$bundle.bundle" "$helpers/$bundle.bundle"
            codesign --force "$PION_CODESIGN_TIMESTAMP" --sign "$EXPANDED_CODE_SIGN_IDENTITY" "$helpers/$bundle.bundle"
        fi
    done
    """, name: "Embed Helpers", basedOnDependencyAnalysis: false)

/// As in Noodle's other apps: Pion already has outbound network access, so Sparkle's separate downloader
/// goes. Removing it changes the framework, so it is signed again, inside out.
let trimSparkle: TargetScript = .post(script: """
    set -euo pipefail
    sparkle="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH/Sparkle.framework"
    rm -rf "$sparkle/Versions/B/XPCServices/Downloader.xpc"
    for component in "$sparkle/Versions/B/XPCServices/Installer.xpc" "$sparkle/Versions/B/Autoupdate" \\
                     "$sparkle/Versions/B/Updater.app" "$sparkle"; do
        codesign --force --options runtime "$PION_CODESIGN_TIMESTAMP" --sign "$EXPANDED_CODE_SIGN_IDENTITY" "$component"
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

/// Packages the Linux kernel and guest file helper for the embedded Computer engine.
let computerRuntime: TargetScript = .post(
    script: #"zsh "$SRCROOT/../../scripts/build-embedded-computer-runtime.sh""#,
    name: "Computer Runtime", basedOnDependencyAnalysis: false
)

/// Pion's Setup and User Guides, from docs/, into the Library item agents read them in: copied, as a link would lead
/// outside the folder an agent may read. docs/ stays their one source.
let libraryGuides: TargetScript = .post(script: """
    set -euo pipefail
    guides="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Pion_PionCore.bundle/Contents/Resources/Library/pion-guides"
    [[ -f "$guides/GUIDE.md" ]] || { echo "error: the Library's pion-guides item is missing from $guides"; exit 1; }
    rm -rf "$guides/tools"
    ditto "$SRCROOT/docs/tools" "$guides/tools"
    for page in setup-guide.md user-guide.md getting-help.md; do ditto "$SRCROOT/docs/$page" "$guides/$page"; done
    """, name: "Library Guides", basedOnDependencyAnalysis: false)

/// A command-line helper the app runs from Contents/Helpers. The app signs it when it embeds it.
func helper(_ name: String, sources: SourceFilesList, dependencies: [TargetDependency],
            infoPlist: InfoPlist? = nil, settings: SettingsDictionary = [:]) -> Target {
    .target(
        name: name,
        destinations: .macOS,
        product: .commandLineTool,
        bundleId: name,
        deploymentTargets: .macOS("26.0"),
        infoPlist: infoPlist,
        sources: sources,
        dependencies: dependencies,
        settings: .settings(base: ["PRODUCT_BUNDLE_IDENTIFIER": .string(name), "CODE_SIGNING_ALLOWED": "NO"]
            .merging(settings) { $1 })
    )
}

let project = Project(
    name: "Pion",
    packages: [
        .local(path: "../../Shared/Product"),
        .local(path: "."),
        .local(path: "../.."),
        .local(path: "../../Shared/SettingsUI"),
        .local(path: "../../Shared/HubLink"),
        .local(path: "../../Shared/Wallpaper"),
        .local(path: "../../Shared/Document"),
        .local(path: "../../Shared/Brand"),
        .local(path: "../../Shared/LaunchChecks"),
        .local(path: "../../Computer"),
        .local(path: "../../Computer/Bridge"),
        .local(path: "../../Computer/Core"),
        .local(path: "../../Computer/Containers"),
        .local(path: "../../Computer/LocalMac"),
        .local(path: "../../Applet"),
        .local(path: "../../Applet/Protocol"),
        .local(path: "../../Browser"),
        .local(path: "../../Browser/BrowserProtocol"),
        .remote(url: "https://github.com/sparkle-project/Sparkle", requirement: .exact("2.9.4")),
    ],
    settings: .settings(
        base: [
            "DEVELOPMENT_TEAM": "S8VNVK39LH",
            "PION_PRODUCT_BUNDLE_ID": "com.pdparchitect.pion",
            "MACOSX_DEPLOYMENT_TARGET": "26.0",
            "ARCHS": "arm64",
            // Noodle's sources are Swift 5.
            "SWIFT_VERSION": "5",
            "MARKETING_VERSION": .string(version),
            "CURRENT_PROJECT_VERSION": .string(version),
            "CODE_SIGN_INJECT_BASE_ENTITLEMENTS": "NO",
        ],
        configurations: [
            .debug(name: "Debug", settings: [
                "PION_APP_BUNDLE_ID": "com.pdparchitect.pion.local",
                "PION_APP_NAME": "Pion Dev",
                "PION_URL_SCHEME": "pion-dev",
                // Beside Noodle's and the Noodle Hubs', so every app can serve its owner's devices from one Mac.
                "PION_PERSONAL_HUB_PORT": "38420",
            ]),
            .release(name: "Release", settings: [
                "PION_APP_BUNDLE_ID": "com.pdparchitect.pion",
                "PION_APP_NAME": "Pion",
                "PION_URL_SCHEME": "pion",
                "PION_PERSONAL_HUB_PORT": "38419",
            ]),
        ]
    ),
    targets: [
        .target(
            name: "Pion",
            destinations: .macOS,
            product: .app,
            productName: "Pion",
            bundleId: "com.pdparchitect.pion",
            deploymentTargets: .macOS("26.0"),
            infoPlist: .file(path: "Support/Info.plist"),
            sources: [
                "Sources/PionApp/**",
                // Applet's engine and storage panel, without the standalone library window, examples or updater.
                "../../Applet/Sources/NoodleApplet/Library.swift",
                "../../Applet/Sources/NoodleApplet/Runtime.swift",
                "../../Applet/Sources/NoodleApplet/WebRunner.swift",
                "../../Applet/Sources/NoodleApplet/Recording.swift",
                "../../Applet/Sources/NoodleApplet/NoodletCard.swift",
                "../../Applet/Sources/NoodleApplet/ClipView.swift",
                "../../Applet/Sources/NoodleApplet/Resources.swift",
                "../../Applet/Sources/NoodleApplet/Permissions.swift",
                "../../Applet/Sources/NoodleApplet/Storage.swift",
                "../../Applet/Sources/NoodleApplet/Secrets.swift",
                "../../Applet/Sources/NoodleApplet/AppletStorageSettingsView.swift",
                // The window background and the effects behind it, the same in Pion and Rook.
                "../Shared/**",
                // Noodle's composer, @mention completion and dictation, the transcript's scrolling, the harness
                // choosers, the Permissions pane, and attachments with their previews, capture and annotation.
                // They depend on nothing else in Noodle's app; Pion's build fails if one ever does.
                "../../Sources/Noodle/ScrollableChatComposer.swift",
                "../../Sources/Noodle/ExternalEventPresentation.swift",
                "../../Sources/Noodle/IncomingCallPanel.swift",
                "../../Sources/Noodle/AppIdentity.swift",
                "../../Sources/Noodle/ComposerFocusSurface.swift",
                "../../Sources/Noodle/ConversationListKeyboardNavigation.swift",
                "../../Sources/Noodle/ComposerAttachmentMenu.swift",
                "../../Sources/Noodle/PrivateShareView.swift",
                "../../Sources/Noodle/ComposerNameCompletion.swift",
                "../../Sources/Noodle/ComposerSendButton.swift",
                "../../Sources/Noodle/KeyboardBindings.swift",
                "../../Sources/Noodle/CommandPalette.swift",
                "../../Sources/Noodle/FirstBotSetup.swift",
                "../../Sources/Noodle/KeybindingsSettingsView.swift",
                "../../Sources/Noodle/VoiceCall.swift",
                "../../Sources/Noodle/VoiceCallToolbar.swift",
                "../../Sources/Noodle/VoiceRecorder.swift",
                "../../Sources/Noodle/VoiceCaptureRecovery.swift",
                "../../Sources/Noodle/VoiceInputDevice.swift",
                "../../Sources/Noodle/VoiceMessagePlayer.swift",
                "../../Sources/Noodle/VoiceMessageComposer.swift",
                "../../Sources/Noodle/HarnessChoosers.swift",
                "../../Sources/Noodle/PermissionsSettingsView.swift",
                "../../Sources/Noodle/AppUpdater.swift",
                "../../Sources/Noodle/AttachmentPreviewController.swift",
                "../../Sources/Noodle/AttachmentDrag.swift",
                "../../Sources/Noodle/ForwardAttachmentSheet.swift",
                "../../Sources/Noodle/PatchReview.swift",
                "../../Sources/Noodle/DocumentPreview.swift",
                "../../Sources/Noodle/FloatingConversations.swift",
                "../../Sources/Noodle/ConversationWindowSession.swift",
                "../../Sources/Noodle/ChatSettingsView.swift",
                "../../Sources/Noodle/MessageReceivedSound.swift",
                "../../Sources/Noodle/ScenarioLauncher.swift",
                "../../Sources/Noodle/ScenarioFilm.swift",
                "../../Sources/Noodle/ProfileCard.swift",
                "../../Sources/Noodle/GroupsSettingsView.swift",
                "../../Sources/Noodle/AgentConfigurationFields.swift",
                "../../Sources/Noodle/ToolAssignmentList.swift",
                "../../Sources/Noodle/StoreErrorAlert.swift",
                "../../Sources/Noodle/AnnotationPopover.swift",
                "../../Sources/Noodle/AnnotationPreview.swift",
                "../../Sources/Noodle/AnnotationContent.swift",
                "../../Sources/Noodle/AnnotationCommands.swift",
                "../../Sources/Noodle/ConversationAnnotation.swift",
                "../../Sources/Noodle/MessageBlocksView.swift",
                "../../Sources/Noodle/ConversationAnnotationContent.swift",
                "../../Sources/Noodle/ScreenCaptureModel.swift",
                "../../Sources/Noodle/ScreenCapturePreview.swift",
                "../../Sources/Noodle/ScreenCaptureService.swift",
                "../../Sources/Noodle/CaptureAttachment.swift",
                "../../Sources/Noodle/AttachmentLayout.swift",
                "../../Sources/Noodle/SheetControls.swift",
                "../../Sources/Noodle/NoodleServices.swift",
                "../../Sources/Noodle/IntentSupport.swift",
                "../../Sources/Noodle/AttachmentInlinePreview.swift",
                "../../Sources/Noodle/NoodletAttachmentCard.swift",
                "../../Sources/Noodle/ConversationCompanionsMenu.swift",
                "../../Sources/Noodle/MessageMarkdownCache.swift",
                "../../Sources/Noodle/MessageLinkPreview.swift",
                "../../Sources/Noodle/MessageParts.swift",
                "../../Sources/Noodle/MessageContextMenu.swift",
                "../../Sources/Noodle/SidebarItemLayout.swift",
                "../../Sources/Noodle/SidebarTasks.swift",
                "../../Sources/Noodle/ComputerController.swift",
                "../../Sources/Noodle/BrowserController.swift",
                "../../Sources/Noodle/CompanionAssignmentPicker.swift",
                "../../Sources/Noodle/TaskBoard.swift",
                "../../Sources/Noodle/TasksWindow.swift",
                "../../Sources/Noodle/SidebarApprovals.swift",
                "../../Sources/Noodle/AgentNotifications.swift",
                "../../Sources/Noodle/GroupMemberPicker.swift",
                "../../Sources/Noodle/BotBudgetSheet.swift",
                "../../Sources/Noodle/DestructiveActionButton.swift",
                "../../Sources/Noodle/TranscriptScrollView.swift",
                "../../Sources/Noodle/ConversationTransition.swift",
                "../../Sources/Noodle/AgentSettingsCheckpoint.swift",
                "../../Sources/Noodle/BotFolderPicker.swift",
                "../../Computer/Sources/NoodleComputer/ComputerViews.swift",
                "../../Computer/Sources/NoodleComputer/ComputerAppearanceView.swift",
                "../../Computer/Sources/NoodleComputer/SSHComputerView.swift",
                "../../Computer/Sources/NoodleComputer/ComputerFilesView.swift",
                "../../Computer/Sources/NoodleComputer/ComputerFileIcons.swift",
                "../../Computer/Sources/NoodleComputer/FileDropDestination.swift",
                "../../Computer/Sources/NoodleComputer/ComputerImageUpdateButton.swift",
                "../../Computer/Sources/NoodleComputer/LocalMacView.swift",
                "../../Computer/Sources/NoodleComputer/StorageView.swift",
                // Noodle Browser's views of one browser, over the browsers Pion runs itself.
                "../../Browser/Sources/NoodleBrowser/BrowserViews.swift",
                "../../Browser/Sources/NoodleBrowser/BrowserPresentation.swift",
                "../../Browser/Sources/NoodleBrowser/BrowserRecordsView.swift",
                "../../Browser/Sources/NoodleBrowser/BrowserProfileEditor.swift",
                "../../Browser/Sources/NoodleBrowser/BrowserIconView.swift",
                "../../Browser/Sources/NoodleBrowser/BrowserBackgroundSheet.swift",
            ],
            resources: compileOnly ? [] : [
                "Support/Assets.xcassets",
                "../../Shared/Product/NOTICE",
                // Harness marks the shared settings draw, from Noodle's catalog.
                "../../Support/Assets.xcassets",
                .folderReference(path: "../../Support/ToolIcons"),
                "Support/AppSymbol.svg",
                .folderReference(path: "../../Computer/Resources/Runtime"),
                "Support/container-registry.json",
                "Images/brand/desktop-wallpaper.png",
            ],
            entitlements: .file(path: "Support/Pion.entitlements"),
            // TODO: Bring back once Pion has a proper release process, in place of the line above:
            // entitlements: .variable("$(PION_ENTITLEMENTS)"),
            scripts: compileOnly ? [] : [embedHelpers, trimSparkle, computerRuntime, libraryGuides],
            dependencies: [
                .package(product: "PionCore"),
                .package(product: "AppletBridge"),
                .package(product: "AppletCore"),
                .package(product: "NoodletRuntime"),
                .package(product: "NoodleAppletTools"),
                .package(product: "ComputerEngine"),
                .package(product: "ComputerCore"),
                .package(product: "BrowserEngine"),
                .package(product: "BrowserService"),
                .package(product: "BrowserBridge"),
                .package(product: "BrowserExternal"),
                .package(product: "NoodleBrowserTools"),
                .package(product: "NoodleBrand"),
                .package(product: "NoodleLaunchChecks"),
                .package(product: "NoodleCore"),
                .package(product: "NoodleRuntime"),
                .package(product: "NoodleRuntimeSettings"),
                .package(product: "HubCore"),
                .package(product: "HubMac"),
                .package(product: "ComputerBridge"),
                .package(product: "NoodleComputerTools"),
                .package(product: "NoodleAudioCapture"),
                .package(product: "NoodleVoicePeer"),
                .package(product: "NoodleSettingsUI"),
                .package(product: "HubLink"),
                .package(product: "NoodleHubClient"),
                .package(product: "NoodleWallpaper"),
                .package(product: "NoodleDocument"),
                .package(product: "Sparkle"),
                .package(product: "NoodleSharing"),
                .target(name: "NoodleAgentHost"),
                .target(name: "messenger"),
                .target(name: "PionKeeper"),
                .target(name: "NoodleAppleAgent"),
                .target(name: "PionShareExtension"),
            ],
            settings: .settings(
                base: signing.merging([
                    "PRODUCT_BUNDLE_IDENTIFIER": "$(PION_APP_BUNDLE_ID)",
                    "PRODUCT_NAME": "$(PION_APP_NAME)",
                    "EXECUTABLE_NAME": "Pion",
                    // TODO: Bring back once Pion has a proper release process:
                    // A public release passes PION_ENTITLEMENTS=Support/Pion-Release.entitlements and the
                    // Developer ID profile they need as PION_PROVISIONING_PROFILE.
                    // "PION_ENTITLEMENTS": "Support/Pion.entitlements",
                    // "PION_PROVISIONING_PROFILE": "",
                    // "PROVISIONING_PROFILE_SPECIFIER": "$(PION_PROVISIONING_PROFILE)",
                    "ASSETCATALOG_COMPILER_APPICON_NAME": "PionIcon",
                    "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": "AccentColor",
                    "ENABLE_USER_SCRIPT_SANDBOXING": "NO",
                    "INFOPLIST_PREPROCESS": "YES",
                    // Updates stay off unless a public release passes
                    // INFOPLIST_PREPROCESSOR_DEFINITIONS=PION_UPDATES_ENABLED=true.
                    "INFOPLIST_PREPROCESSOR_DEFINITIONS": "PION_UPDATES_ENABLED=false",
                    // The helper phases sign without a timestamp; public releases pass PION_CODESIGN_TIMESTAMP=--timestamp.
                    "PION_CODESIGN_TIMESTAMP": "--timestamp=none",
                    "INFOPLIST_OTHER_PREPROCESSOR_FLAGS": "-traditional",
                ]) { $1 },
                configurations: [
                    .debug(name: "Debug", settings: [
                        "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "$(inherited) DEBUG PION_DEV_HOOKS NOODLE_DEV_HOOKS",
                        "CODE_SIGN_INJECT_BASE_ENTITLEMENTS": "YES",
                        "ENABLE_DEBUG_DYLIB": "NO",
                    ]),
                    .release(name: "Release"),
                ]
            )
        ),
        .target(
            name: "PionAppTests",
            destinations: .macOS,
            product: .unitTests,
            bundleId: "com.pdparchitect.pion.tests",
            deploymentTargets: .macOS("26.0"),
            infoPlist: .default,
            // Test the model without launching the app or starting anyone's harnesses.
            sources: ["Tests/PionAppTests/**", "Sources/PionApp/PionModel.swift", "../Shared/MessageBodyRenderer.swift", "../Shared/AuditLog.swift", "../Shared/MenuBar.swift",
                      "../../Sources/Noodle/MessageMarkdownCache.swift",
                      "Sources/PionApp/WindowState.swift", "Sources/PionApp/KeepRunning.swift", "Sources/PionApp/Style.swift", "../../Sources/Noodle/SheetControls.swift", "../Shared/BackdropGames.swift",
                      "../../Sources/Noodle/AgentSettingsCheckpoint.swift", "../../Sources/Noodle/ComputerController.swift",
                      "../../Sources/Noodle/BrowserController.swift",
                      "../../Sources/Noodle/CompanionAssignmentPicker.swift", "Sources/PionApp/ScenarioComputers.swift"],
            dependencies: [.package(product: "NoodleCore"), .package(product: "NoodleRuntime"), .package(product: "PionCore"),
                           .package(product: "HubLink"), .package(product: "NoodleBrand"), .package(product: "NoodleRuntimeSettings"),
                           .package(product: "NoodleLaunchChecks"),
                           .package(product: "HubCore"), .package(product: "HubMac"),
                           .package(product: "ComputerBridge"), .package(product: "ComputerCore"), .package(product: "ComputerEngine"),
                           .package(product: "NoodleComputerTools"), .package(product: "NoodleHubClient"),
                           .package(product: "AppletBridge"), .package(product: "NoodleAppletTools"),
                           .package(product: "BrowserBridge"), .package(product: "NoodleBrowserTools")],
            settings: .settings(base: ["CODE_SIGNING_ALLOWED": "NO", "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "$(inherited) PION_DEV_HOOKS"])
        ),
        // Send to Pion: Noodle's Share extension, sharing only the app group it hands items over in.
        .target(
            name: "PionShareExtension",
            destinations: .macOS,
            product: .appExtension,
            bundleId: "com.pdparchitect.pion.share",
            deploymentTargets: .macOS("26.0"),
            infoPlist: .file(path: "Support/ShareExtension-Info.plist"),
            sources: ["../../Sources/NoodleShareExtension/**"],
            entitlements: .file(path: "Support/ShareExtension.entitlements"),
            dependencies: [.package(product: "NoodleSharing")],
            settings: .settings(base: signing.merging([
                "PRODUCT_BUNDLE_IDENTIFIER": "$(PION_APP_BUNDLE_ID).share",
                "PRODUCT_NAME": "PionShare",
                "EXECUTABLE_NAME": "PionShareExtension",
            ]) { $1 })
        ),
        // Launches harnesses under their sandbox. It accepts Pion alone, and Pion accepts it alone.
        .target(
            name: "NoodleAgentHost",
            destinations: .macOS,
            product: .xpc,
            bundleId: "com.pdparchitect.pion.agent-host",
            deploymentTargets: .macOS("26.0"),
            infoPlist: .extendingDefault(with: [
                "CFBundleName": "Pion Agent Host",
                "CFBundleShortVersionString": "$(MARKETING_VERSION)",
                "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
                "XPCService": ["ServiceType": "Application", "JoinExistingSession": true],
                "NoodleSigningTeam": "$(DEVELOPMENT_TEAM)",
                "NoodleProductIdentifier": "$(PION_PRODUCT_BUNDLE_ID)",
                "NoodleApplicationIdentifier": "$(PION_APP_BUNDLE_ID)",
                "NoodleAgentHostService": "$(PION_APP_BUNDLE_ID).agent-host",
            ]),
            sources: ["../../Sources/NoodleAgentHost/**"],
            dependencies: [.package(product: "NoodleCore"), .package(product: "NoodleAgentBridge")],
            settings: .settings(base: signing.merging([
                "PRODUCT_BUNDLE_IDENTIFIER": "$(PION_APP_BUNDLE_ID).agent-host",
                "PRODUCT_NAME": "NoodleAgentHost",
            ]) { $1 })
        ),
        helper("messenger", sources: ["../../Sources/NoodleMessenger/**"],
               dependencies: [.package(product: "BuildInformation"), .package(product: "NoodleCore"), .package(product: "NoodleToolScripting")],
               // The workspace copy parses --attach before contacting Pion.
               infoPlist: .dictionary(["EmbeddedAppletScheme": "$(PION_URL_SCHEME)-applet",
                                       "NoodleProductIdentifier": "$(PION_PRODUCT_BUNDLE_ID)"]),
               settings: ["CREATE_INFOPLIST_SECTION_IN_BINARY": "YES"]),
        // Noodle Hub's helper, opening Pion again instead.
        helper("PionKeeper", sources: ["../../Hub/Sources/HubKeeper/**"],
               dependencies: [.package(product: "NoodleLaunchChecks")],
               infoPlist: .dictionary(["CFBundleIdentifier": "$(PION_APP_BUNDLE_ID).keeper",
                                       "CFBundleName": "$(PION_APP_NAME)",
                                       "CFBundlePackageType": "TOOL",
                                       "LSBackgroundOnly": true,
                                       "NoodleKeptApp": "$(PION_APP_BUNDLE_ID)",
                                       "NoodleKeeperGroup": "$(DEVELOPMENT_TEAM).$(PION_APP_BUNDLE_ID).sharing"]),
               settings: ["CREATE_INFOPLIST_SECTION_IN_BINARY": "YES"]),
        helper("NoodleAppleAgent", sources: ["../../Sources/NoodleAppleAgent/**"],
               dependencies: [.package(product: "NoodleCore"), .package(product: "NoodleAppleRuntime")],
               settings: [
                   "OTHER_LDFLAGS": "$(inherited) -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker $(SRCROOT)/../../Support/AppleAgent-Info.plist",
               ]),
    ]
)
