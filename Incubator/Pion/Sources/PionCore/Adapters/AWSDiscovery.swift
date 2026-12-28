// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore

extension AWS {
    /// Config supplies generic discovery and service-specific configuration without adding a second implementation
    /// for each resource type. It is an inventory of what Config discovered, never proof of a complete live estate.
    struct FindResources: ServiceOperation {
        struct Input: Decodable, Sendable {
            let resourceType: String, resourceName: String?, nextToken: String?, region: String?, account: String?
            let limit: Int?
        }
        static let name = "find-resources"
        static let capped = true
        static let jobs: Set<ToolJob> = [.detection, .audit]
        static let summary = "Discover resources of any type AWS Config supports, with their recorded configuration, endpoints and capture times. Only Config's inventory, which may be incomplete or stale. One resumable page."
        static let input = JSONSchema.object([
            "resourceType": .string("AWS Config resource type, such as AWS::EC2::Instance, AWS::ElasticLoadBalancingV2::LoadBalancer or AWS::RDS::DBInstance."),
            "resourceName": .string("An exact resource name, optionally."),
            "nextToken": .string("The previous nextPageToken. Keep account, region, resourceType and resourceName unchanged."),
            "limit": .integer("Resources per page, 1–100; 100 by default.", minimum: 1, maximum: 100),
            "region": AWS.regionInput, "account": AWS.accountInput,
        ], required: ["resourceType"])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let type = input.resourceType.trimmingCharacters(in: .whitespacesAndNewlines)
            guard type.range(of: #"^AWS::[A-Za-z0-9]+::[A-Za-z0-9]+$"#, options: .regularExpression) != nil else {
                throw ServiceError.input("Give an AWS Config resource type such as AWS::EC2::Instance.")
            }
            let limit = try ReadLimit.listed(input.limit, 100, maximum: 100, "Read between 1 and 100 resources per page.")
            let target = try await AWS.target(.config, region: input.region, account: input.account, on: service)
            var identifiers: [JSON] = [], keys: [[String: String]] = [], resources: [JSON] = [], problem: String?, token = input.nextToken
            // One page, or every page for everything: Config gives up to 100 of either at a time.
            repeat {
                var body: [String: Any] = ["resourceType": type, "limit": min(100, limit - identifiers.count), "includeDeletedResources": false]
                if let name = input.resourceName { body["resourceName"] = name }
                if let token { body["nextToken"] = token }
                let asked = body
                let listing = try await AWS.read("AWS Config's resource inventory", needs: ["config:ListDiscoveredResources"]) {
                    try await AWS.call(target, operation: "StarlingDoveService.ListDiscoveredResources", body: asked)
                }
                token = listing["nextToken"]?.text.flatMap { $0.isEmpty ? nil : $0 }
                let page = try Self.optionalList(listing["resourceIdentifiers"])
                identifiers += page
                let pageKeys: [[String: String]] = try page.map { item in
                    guard let id = item["resourceId"]?.text, let recordedType = item["resourceType"]?.text, recordedType == type else {
                        throw ServiceError.unreadable
                    }
                    return ["resourceId": id, "resourceType": recordedType]
                }
                keys += pageKeys
                guard !pageKeys.isEmpty, problem == nil else { continue }
                do {
                    let details = try await AWS.read("AWS Config's resource configurations", needs: ["config:BatchGetResourceConfig"]) {
                        try await AWS.call(target, operation: "StarlingDoveService.BatchGetResourceConfig", body: ["resourceKeys": pageKeys])
                    }
                    let items = try Self.optionalList(details["baseConfigurationItems"])
                    resources += items.map { item in
                        guard case .object(var fields) = item else { return item }
                        if let configuration = fields["configuration"]?.text,
                           let value = try? JSONDecoder().decode(JSON.self, from: Data(configuration.utf8)) {
                            fields["configuration"] = value
                        }
                        return .object(fields)
                    }
                } catch { problem = error.localizedDescription }
            } while token != nil && ReadLimit.lifted && identifiers.count < limit
            let returned = Set(resources.compactMap { $0["resourceId"]?.text })
            let missing = keys.compactMap { $0["resourceId"] }.filter { !returned.contains($0) }
            var lines = ["AWS Config discovered \(identifiers.count) \(type) resources in \(target.place).",
                         "This covers only AWS Config's discovery in this account and region; configurations may be stale or unavailable for resources it is not recording. It does not establish complete live inventory. Tags are not included by Config's batch read."]
            lines += identifiers.prefix(20).map { "\($0["resourceId"]?.text ?? "?")\($0["resourceName"]?.text.map { " (\($0))" } ?? "")" }
            if !missing.isEmpty { lines.append("Configuration unavailable for: " + missing.joined(separator: ", ") + ". These resources remain in identifiers; their details are unknown.") }
            if let problem { lines.append("Configurations could not be read: \(problem)") }
            if token != nil { lines.append("More resources remain. Continue with nextPageToken as nextToken and the same scope and filters.") }
            struct Found: Encodable {
                let account: String, region: String, resourceType: String
                let identifiers: [JSON], resources: [JSON], missingConfiguration: [String], configurationError: String?
                let nextPageToken: String?, complete: Bool
            }
            return try ServiceResult(text: lines.joined(separator: "\n"), structured: Found(
                account: target.account.id, region: target.region, resourceType: type, identifiers: identifiers,
                resources: resources, missingConfiguration: missing, configurationError: problem, nextPageToken: token,
                complete: token == nil && missing.isEmpty && problem == nil))
        }

        /// Both lists are optional in AWS's service model: an omitted list is empty, while a present value
        /// of another kind is malformed. Missing configurations still leave their identifiers unassessed.
        private static func optionalList(_ value: JSON?) throws -> [JSON] {
            guard let value else { return [] }
            guard case .array(let items) = value else { throw ServiceError.unreadable }
            return items
        }
    }
}
