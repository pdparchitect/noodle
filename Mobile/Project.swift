// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import ProjectDescription

// Noodle for iPhone and iPad as an Xcode project. Debug is Noodle Dev, Release is Noodle.
let version = (try? String(contentsOfFile: "VERSION", encoding: .utf8))?
    .trimmingCharacters(in: .whitespacesAndNewlines) ?? "0.0.0"

// Only the separate internal TestFlight build includes the keyboard.
let trial = Environment.keyboardTrial.getBoolean(default: false)
let keyboard: [Target] = trial ? [
    // Standalone dictation trial. No shared group, Hub access or field data in the app.
    .target(
        name: "NoodleMobileKeyboard",
        destinations: .iOS,
        product: .appExtension,
        productName: "NoodleMobileKeyboard",
        bundleId: "com.pdparchitect.noodle.mobile.keyboard",
        deploymentTargets: .iOS("26.0"),
        infoPlist: .extendingDefault(with: [
            "CFBundleDisplayName": "$(MOBILE_APP_NAME) Dictation",
            "CFBundleShortVersionString": "$(MARKETING_VERSION)",
            "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
            "NSMicrophoneUsageDescription": "Listen while you tap Speak in Noodle Dictation.",
            "NSSpeechRecognitionUsageDescription": "Transcribe dictation on this device.",
            "NSExtension": [
                "NSExtensionPointIdentifier": "com.apple.keyboard-service",
                "NSExtensionPrincipalClass": "$(PRODUCT_MODULE_NAME).DictationKeyboard",
                "NSExtensionAttributes": [
                    "IsASCIICapable": false, "PrefersRightToLeft": false,
                    "PrimaryLanguage": "en-US", "RequestsOpenAccess": true,
                ],
            ],
        ]),
        sources: ["Sources/NoodleMobileKeyboard/**"],
        settings: .settings(base: [
            "PRODUCT_BUNDLE_IDENTIFIER": "$(MOBILE_APP_BUNDLE_ID).keyboard",
            "CODE_SIGN_STYLE": "Automatic",
            "APPLICATION_EXTENSION_API_ONLY": "YES",
        ])
    ),
] : []

let project = Project(
    name: "NoodleMobile",
    packages: [.local(path: "../Shared/HubLink"), .local(path: "../Shared/Wallpaper"), .local(path: "../Shared/Brand"),
               .local(path: "../Shared/Patch"), .local(path: "../Shared/Document"), .local(path: "../Applet/Protocol"),
               .local(path: "../Shared/Product"),
               // As Noodle Computer pins it, for the terminals of a Hub's computers.
               .remote(url: "https://github.com/migueldeicaza/SwiftTerm.git", requirement: .exact("1.20.0"))],
    settings: .settings(
        base: [
            "DEVELOPMENT_TEAM": "S8VNVK39LH",
            "IPHONEOS_DEPLOYMENT_TARGET": "26.0",
            "SWIFT_VERSION": "6",
            "MARKETING_VERSION": .string(version),
            "CURRENT_PROJECT_VERSION": .string(version),
        ],
        configurations: [
            .debug(name: "Debug", settings: [
                "MOBILE_APP_BUNDLE_ID": "com.pdparchitect.noodle.mobile.local",
                "MOBILE_APP_NAME": "Noodle Dev",
                "MOBILE_CLOUDKIT_ENVIRONMENT": "Development",
            ]),
            .release(name: "Release", settings: [
                "MOBILE_APP_BUNDLE_ID": "com.pdparchitect.noodle.mobile",
                "MOBILE_APP_NAME": "Noodle",
                "MOBILE_CLOUDKIT_ENVIRONMENT": "Production",
            ]),
        ]
    ),
    targets: [
        .target(
            name: "NoodleMobile",
            destinations: .iOS,
            product: .app,
            productName: "NoodleMobile",
            bundleId: "com.pdparchitect.noodle.mobile",
            deploymentTargets: .iOS("26.0"),
            infoPlist: .extendingDefault(with: [
                "CFBundleDisplayName": "$(MOBILE_APP_NAME)",
                "CFBundleShortVersionString": "$(MARKETING_VERSION)",
                "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
                "UILaunchScreen": [:],
                "UIApplicationSceneManifest": ["UIApplicationSupportsMultipleScenes": true],
                // Only the system's own encryption, so TestFlight asks no export question.
                "ITSAppUsesNonExemptEncryption": false,
                // Invitation links and QR codes are noodle://join-hub links, the same as on the Mac.
                "CFBundleURLTypes": [["CFBundleURLName": "$(MOBILE_APP_BUNDLE_ID)", "CFBundleURLSchemes": ["noodle"]]],
                "NSBluetoothAlwaysUsageDescription": "Noodlets you open connect to the Bluetooth devices you choose when they ask.",
                "NSCameraUsageDescription": "Noodle takes photos you send or use as your picture, scans the QR code of a Noodle Hub invitation, and noodlets you open use the camera when they ask.",
                // Without it the share sheet leaves out Save Image.
                "NSPhotoLibraryAddUsageDescription": "Noodle saves pictures and videos from conversations to your photos when you choose Save.",
                "NSLocalNetworkUsageDescription": "Noodle connects to your Noodle Hub on this network.",
                "NSMicrophoneUsageDescription": .string((trial ? "Dictate with Noodle Dictation. " : "") + "Record voice messages you choose to send and comments you dictate, transcribed on this device, talk with bots on calls you start, and let noodlets you open listen when they ask."),
                // A call keeps going with the screen locked or another app in front; CallKit refuses calls without voip.
                // Replies read on another device reach the app in silence, to take them off its icon.
                "UIBackgroundModes": ["audio", "voip", "remote-notification"],
                // Shared with the notification and share extensions, which reach the Hubs kept there, and the widgets.
                "NoodleAppGroup": "group.$(MOBILE_APP_BUNDLE_ID)",
                // Conversations told to iOS, which the share sheet suggests and reply notifications show as messages.
                "NSUserActivityTypes": ["INSendMessageIntent"],
                // A mouse or trackpad on iPad clicks as a pointer, not a finger, so a right-click opens a message's actions.
                "UIApplicationSupportsIndirectInputEvents": true,
                // Metal shaders, which conversations take as backgrounds, as Xcode names them on the Mac.
                "UTImportedTypeDeclarations": [[
                    "UTTypeIdentifier": "com.apple.metal",
                    "UTTypeDescription": "Metal Shader",
                    "UTTypeConformsTo": ["public.source-code"],
                    "UTTypeTagSpecification": ["public.filename-extension": ["metal"]],
                ]],
            ].merging(trial ? ["NSSpeechRecognitionUsageDescription": "Transcribe dictation on this device."] : [:]) { _, new in new }),
            // The Control Center action must also run in the foreground app.
            sources: ["Sources/NoodleMobile/**", "Sources/Shared/**", "Sources/NoodleMobileWidgets/BotEntity.swift",
                      "Sources/NoodleMobileWidgets/AgentIntents.swift", "../Sources/Noodle/NoodletSharing.swift"],
            // The Mac's samples of each harness voice, to hear before choosing one.
            resources: ["Support/Assets.xcassets", .folderReference(path: "../Support/VoicePreviews")],
            entitlements: .file(path: "Support/NoodleMobile.entitlements"),
            dependencies: [.package(product: "HubLink"), .package(product: "NoodleWallpaperCore"), .package(product: "NoodleBrand"),
                           .package(product: "NoodletRuntime"), .package(product: "NoodlePatch"), .package(product: "NoodleDocument"),
                           .package(product: "ProductIdentity"), .package(product: "SwiftTerm"),
                           .target(name: "NoodleMobileNotifications"), .target(name: "NoodleMobileShare"),
                           .target(name: "NoodleMobileWidgets")] + (trial ? [.target(name: "NoodleMobileKeyboard")] : []),
            settings: .settings(base: [
                "PRODUCT_BUNDLE_IDENTIFIER": "$(MOBILE_APP_BUNDLE_ID)",
                "CODE_SIGN_STYLE": "Automatic",
                "SWIFT_ACTIVE_COMPILATION_CONDITIONS": .string(trial ? "$(inherited) NOODLE_KEYBOARD_TRIAL" : "$(inherited)"),
                "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
                "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": "",
            ])
        ),
        // Names the bot and shows its reply in a notification of unread replies, asking the Hub.
        .target(
            name: "NoodleMobileNotifications",
            destinations: .iOS,
            product: .appExtension,
            productName: "NoodleMobileNotifications",
            bundleId: "com.pdparchitect.noodle.mobile.notifications",
            deploymentTargets: .iOS("26.0"),
            infoPlist: .extendingDefault(with: [
                "CFBundleDisplayName": "$(MOBILE_APP_NAME)",
                "CFBundleShortVersionString": "$(MARKETING_VERSION)",
                "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
                "NoodleAppGroup": "group.$(MOBILE_APP_BUNDLE_ID)",
                "NSExtension": [
                    "NSExtensionPointIdentifier": "com.apple.usernotifications.service",
                    "NSExtensionPrincipalClass": "$(PRODUCT_MODULE_NAME).NotificationService",
                ],
            ]),
            sources: ["Sources/NoodleMobileNotifications/**", "Sources/Shared/**"],
            entitlements: .file(path: "Support/NoodleMobileNotifications.entitlements"),
            dependencies: [.package(product: "HubLink"), .package(product: "ProductIdentity")],
            settings: .settings(base: [
                "PRODUCT_BUNDLE_IDENTIFIER": "$(MOBILE_APP_BUNDLE_ID).notifications",
                "CODE_SIGN_STYLE": "Automatic",
            ])
        ),
        // Noodle in the share sheet: sends what another app shares to a bot or group, straight to its Hub.
        .target(
            name: "NoodleMobileShare",
            destinations: .iOS,
            product: .appExtension,
            productName: "NoodleMobileShare",
            bundleId: "com.pdparchitect.noodle.mobile.share",
            deploymentTargets: .iOS("26.0"),
            infoPlist: .extendingDefault(with: [
                "CFBundleDisplayName": "$(MOBILE_APP_NAME)",
                "CFBundleShortVersionString": "$(MARKETING_VERSION)",
                "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
                "NoodleAppGroup": "group.$(MOBILE_APP_BUNDLE_ID)",
                "NSExtension": [
                    "NSExtensionPointIdentifier": "com.apple.share-services",
                    "NSExtensionPrincipalClass": "$(PRODUCT_MODULE_NAME).ShareViewController",
                    "NSExtensionAttributes": [
                        "NSExtensionActivationRule": [
                            "NSExtensionActivationSupportsImageWithMaxCount": 10,
                            "NSExtensionActivationSupportsMovieWithMaxCount": 10,
                            "NSExtensionActivationSupportsFileWithMaxCount": 10,
                            "NSExtensionActivationSupportsWebURLWithMaxCount": 1,
                            "NSExtensionActivationSupportsText": true,
                        ],
                        // The conversations iOS suggests at the top of the share sheet open here.
                        "IntentsSupported": ["INSendMessageIntent"],
                    ],
                ],
            ]),
            sources: ["Sources/NoodleMobileShare/**", "Sources/Shared/**"],
            entitlements: .file(path: "Support/NoodleMobileShare.entitlements"),
            dependencies: [.package(product: "HubLink"), .package(product: "ProductIdentity")],
            settings: .settings(base: [
                "PRODUCT_BUNDLE_IDENTIFIER": "$(MOBILE_APP_BUNDLE_ID).share",
                "CODE_SIGN_STYLE": "Automatic",
            ])
        ),
        // Bots on the Home Screen and Lock Screen, as the app last left them in its group; a tap opens the bot's chat.
        // HubLink reads status with a separate key. The widget never opens a phone pairing.
        .target(
            name: "NoodleMobileWidgets",
            destinations: .iOS,
            product: .appExtension,
            productName: "NoodleMobileWidgets",
            bundleId: "com.pdparchitect.noodle.mobile.widgets",
            deploymentTargets: .iOS("26.0"),
            infoPlist: .extendingDefault(with: [
                "CFBundleDisplayName": "$(MOBILE_APP_NAME)",
                "CFBundleShortVersionString": "$(MARKETING_VERSION)",
                "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
                "NoodleAppGroup": "group.$(MOBILE_APP_BUNDLE_ID)",
                "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"],
            ]),
            sources: ["Sources/NoodleMobileWidgets/**", "Sources/Shared/BotWidgets.swift"],
            entitlements: .file(path: "Support/NoodleMobileWidgets.entitlements"),
            dependencies: [.package(product: "HubLink"), .sdk(name: "WidgetKit", type: .framework), .sdk(name: "AppIntents", type: .framework)],
            settings: .settings(base: [
                "PRODUCT_BUNDLE_IDENTIFIER": "$(MOBILE_APP_BUNDLE_ID).widgets",
                "CODE_SIGN_STYLE": "Automatic",
            ])
        ),
        // Runs inside the app, so it sees the bundle as the phone does.
        .target(
            name: "NoodleMobileTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "com.pdparchitect.noodle.mobile.tests",
            deploymentTargets: .iOS("26.0"),
            infoPlist: .default,
            sources: ["Tests/NoodleMobileTests/**"],
            dependencies: [.target(name: "NoodleMobile")],
            settings: .settings(base: ["CODE_SIGN_STYLE": "Automatic"])
        ),
    ] + keyboard,
    schemes: [
        .scheme(
            name: "NoodleMobile",
            buildAction: .buildAction(targets: ["NoodleMobile"]),
            testAction: .targets(["NoodleMobileTests"]),
            runAction: .runAction(executable: "NoodleMobile"),
            archiveAction: .archiveAction(configuration: "Release")
        ),
    ]
)
