// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import ProductIdentity

enum ToolOAuthConfigurations {
    static func google(id: String, name: String, summary: String, defaultInstructions: String, iconName: String,
                       service: String, scopes: [String],
                       bundleIdentifier: String = MCPOAuthConfiguration.applicationBundleIdentifier) -> ToolDefinition {
        let clients = googleClients.contains { $0.bundleIdentifier == bundleIdentifier } ? googleClients : []
        let field = ToolField(key: "clientID", title: "Client ID",
                              placeholder: clients.isEmpty ? "1234-abc.apps.googleusercontent.com" : "Use \(ProductIdentity.current.name)’s client",
                              kind: .identifier)
        let scopes = scopes.map { "https://www.googleapis.com/auth/" + $0 }
        let endpoint = "https://\(service.lowercased())mcp.googleapis.com/mcp/v1"
        let configuration = ToolConnectionConfiguration(endpointTemplate: endpoint, fields: [field],
            oauth: .google(scopes: scopes, clients: clients), oauthClientField: field.key)
        var setup: [String] = []
        if !clients.isEmpty {
            setup.append("Leave **Client ID** blank to use \(ProductIdentity.current.name)’s client, or follow these steps to use your own.")
        }
        setup += [
            "In your [Google Cloud project](https://console.cloud.google.com/apis/library), enable **\(name) API** and **\(service) MCP API**.",
            "Set up [Google Auth Platform](https://console.cloud.google.com/auth/overview) for the people who will sign in. Under [Data Access](https://console.cloud.google.com/auth/scopes), add \(scopes.map { "`\($0)`" }.joined(separator: " and ")).",
            "Under [Clients](https://console.cloud.google.com/auth/clients), create an **iOS** client with bundle ID `\(bundleIdentifier)`. Select **Use this client for an AI-powered agent**.",
            "Paste its **Client ID** here and sign in with Google."
        ]
        return ToolDefinition(id: id, name: name, summary: summary, defaultInstructions: defaultInstructions, iconName: iconName,
                              configuration: .connection(configuration), setup: setup)
    }

    private static let googleClients = [
        googleClient(id: "183234845746-flond96hao8g0cll1boruegemodo9fe5.apps.googleusercontent.com",
                     bundleIdentifier: "com.pdparchitect.noodle"),
        googleClient(id: "183234845746-9homesnd85b490uj2ak37rpk0svtveap.apps.googleusercontent.com",
                     bundleIdentifier: "com.pdparchitect.noodle.local")
    ]

    private static func googleClient(id: String, bundleIdentifier: String) -> MCPOAuthClientConfiguration {
        .google(id: id, bundleIdentifier: bundleIdentifier)
    }
}

public extension MCPOAuthConfiguration {
    /// The app that receives the sign-in. Its helper carries the same application identifier.
    static let applicationBundleIdentifier = Bundle.main.object(forInfoDictionaryKey: "NoodleApplicationIdentifier") as? String
        ?? (Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main.bundleIdentifier : nil)
        ?? ProductIdentity.current.identifier

    /// An organisation's own client returns to the app's bundle ID as a URL scheme.
    static func accountRedirectURI(for bundleIdentifier: String = applicationBundleIdentifier) -> String {
        bundleIdentifier + ":/oauth2callback"
    }

    /// Signing in with Google through an app's own clients, one for each of its builds.
    static func google(scopes: [String], clients: [MCPOAuthClientConfiguration], optionalScopes: [String] = []) -> MCPOAuthConfiguration {
        MCPOAuthConfiguration(
            issuer: URL(string: "https://accounts.google.com")!,
            authorizationEndpoint: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!,
            tokenEndpoint: URL(string: "https://oauth2.googleapis.com/token")!,
            clients: clients, scopes: scopes,
            authorizationParameters: ["access_type": "offline", "prompt": "consent select_account"],
            usesResourceIndicator: false, revocationEndpoint: URL(string: "https://oauth2.googleapis.com/revoke")!,
            unlistedScopes: optionalScopes)
    }
}

public extension MCPOAuthClientConfiguration {
    /// A Google iOS client of the build with `bundleIdentifier`. Google returns to the scheme made from its ID, which
    /// that build's Info.plist lists.
    static func google(id: String, bundleIdentifier: String) -> MCPOAuthClientConfiguration {
        let scheme = id.split(separator: ".").reversed().joined(separator: ".")
        return MCPOAuthClientConfiguration(id: id, bundleIdentifier: bundleIdentifier, redirectURI: URL(string: scheme + ":/oauth2callback")!)
    }
}
