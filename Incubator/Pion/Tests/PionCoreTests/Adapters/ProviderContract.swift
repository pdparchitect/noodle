// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CoreFoundation
import Foundation
import XCTest

/// Test-only contract checks against pinned provider models, independent of the adapter's schemas and fixtures.
/// This covers structural constraints, wire names, methods, paths, versions, scopes and pagination. It does not
/// prove IAM grants, service configuration, network reachability or protocol behavior on a real cloud account.
struct ProviderContract {
    let document: [String: Any]
    let definitions: [String: Any]

    struct Violation: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    init(_ name: String) throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "APIContracts"))
        try self.init(document: XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]))
    }

    init(document: [String: Any]) {
        self.document = document
        if let shapes = document["shapes"] as? [String: [String: Any]] {
            definitions = shapes.mapValues(Self.awsSchema)
        } else {
            definitions = (document["schemas"] ?? document["definitions"] ?? (document["components"] as? [String: Any])?["schemas"])
                as? [String: Any] ?? [:]
        }
    }

    /// What a `#/…` reference points at in the document, such as `#/components/parameters/limit`.
    private func resolve(_ reference: String) -> Any? {
        guard reference.hasPrefix("#/") else { return nil }
        return reference.dropFirst(2).split(separator: "/").reduce(document as Any?) { node, key in
            (node as? [String: Any])?[key.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")]
        }
    }

    func resolved(_ node: [String: Any]) -> [String: Any] {
        (node["$ref"] as? String).flatMap { resolve($0) as? [String: Any] }.map(resolved) ?? node
    }

    private static func awsSchema(_ shape: [String: Any]) -> [String: Any] {
        var schema: [String: Any] = [:]
        let type = shape["type"] as? String ?? ""
        switch type {
        case "structure":
            schema["type"] = "object"
            schema["properties"] = (shape["members"] as? [String: [String: Any]] ?? [:]).mapValues { ["$ref": $0["shape"]!] }
            schema["required"] = shape["required"]
            schema["additionalProperties"] = false
        case "list":
            schema["type"] = "array"
            schema["items"] = ["$ref": (shape["member"] as! [String: Any])["shape"]!]
            schema["minItems"] = shape["min"]; schema["maxItems"] = shape["max"]
        case "map":
            schema["type"] = "object"
            schema["additionalProperties"] = ["$ref": (shape["value"] as! [String: Any])["shape"]!]
        case "integer", "long": schema["type"] = "integer"
        case "double", "float": schema["type"] = "number"
        case "timestamp": schema["type"] = ["string", "number"]
        case "blob": schema["type"] = "string"
        default: schema["type"] = type
        }
        if type == "string" {
            schema["minLength"] = shape["min"]; schema["maxLength"] = shape["max"]
        } else if ["integer", "long", "double", "float"].contains(type) {
            schema["minimum"] = shape["min"]; schema["maximum"] = shape["max"]
        }
        for key in ["enum", "pattern"] { schema[key] = shape[key] }
        return schema
    }

    func validate(_ value: Any, schema: [String: Any], path: String = "$", depth: Int = 0, requestBounds: Bool = true) throws {
        guard depth < 100 else { throw Violation("\(path): recursive schema exceeds test limit") }
        if let reference = schema["$ref"] as? String {
            let name = reference.components(separatedBy: "/").last!
            guard let target = (resolve(reference) ?? definitions[name]) as? [String: Any] else { throw Violation("Unknown provider schema \(reference)") }
            try validate(value, schema: target, path: path, depth: depth + 1, requestBounds: requestBounds)
            return
        }
        // OpenAPI 3.0 marks a value that may be null this way; 3.1 lists "null" among the types instead.
        if value is NSNull, schema["nullable"] as? Bool == true { return }
        if let all = schema["allOf"] as? [[String: Any]] {
            for part in all { try validate(value, schema: part, path: path, depth: depth + 1, requestBounds: requestBounds) }
        }
        for key in ["oneOf", "anyOf"] {
            guard let choices = schema[key] as? [[String: Any]] else { continue }
            let fits = choices.filter { (try? validate(value, schema: $0, path: path, depth: depth + 1, requestBounds: requestBounds)) != nil }
            guard key == "anyOf" ? !fits.isEmpty : fits.count == 1 else { throw Violation("\(path): fits \(fits.count) of the provider's \(key) choices") }
        }
        let types = (schema["type"] as? String).map { [$0] } ?? schema["type"] as? [String] ?? []
        let number = value as? NSNumber
        let boolean = number.map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
        func matches(_ type: String) throws -> Bool {
            switch type {
            case "object": return value is [String: Any]
            case "array": return value is [Any]
            case "string": return value is String
            case "number": return number != nil && !boolean
            case "integer": return number != nil && !boolean && number!.doubleValue.rounded() == number!.doubleValue
            case "boolean": return boolean
            case "null": return value is NSNull
            case "any": return true // Google's free-form resource.data deliberately has no service-specific schema.
            default: throw Violation("Unsupported provider schema type \(type)")
            }
        }
        if !types.isEmpty, try !types.contains(where: matches) { throw Violation("\(path): expected \(types.joined(separator: " or "))") }
        if let values = schema["enum"] as? [String], let text = value as? String, !values.contains(text) {
            throw Violation("\(path): value outside provider enum")
        }
        if let object = value as? [String: Any] {
            for key in schema["required"] as? [String] ?? [] where object[key] == nil { throw Violation("\(path).\(key): required by provider") }
            let properties = schema["properties"] as? [String: [String: Any]] ?? [:]
            for (key, item) in object {
                if let property = properties[key] { try validate(item, schema: property, path: "\(path).\(key)", depth: depth + 1, requestBounds: requestBounds) }
                else if let extra = schema["additionalProperties"] as? [String: Any] {
                    try validate(item, schema: extra, path: "\(path).\(key)", depth: depth + 1, requestBounds: requestBounds)
                } else if schema["additionalProperties"] as? Bool == false { throw Violation("\(path).\(key): not in provider model") }
            }
        }
        if let array = value as? [Any] {
            if requestBounds { try bounds(Double(array.count), minimum: schema["minItems"], maximum: schema["maxItems"], path: path) }
            if let itemSchema = schema["items"] as? [String: Any] {
                for (index, item) in array.enumerated() { try validate(item, schema: itemSchema, path: "\(path)[\(index)]", depth: depth + 1, requestBounds: requestBounds) }
            }
        }
        if let text = value as? String {
            if requestBounds { try bounds(Double(text.count), minimum: schema["minLength"], maximum: schema["maxLength"], path: path) }
            if requestBounds, let pattern = schema["pattern"] as? String, text.range(of: pattern, options: .regularExpression) == nil {
                throw Violation("\(path): does not match provider pattern")
            }
        }
        if requestBounds, let number, !boolean {
            try bounds(number.doubleValue, minimum: schema["minimum"], maximum: schema["maximum"], path: path)
        }
    }

    private func bounds(_ value: Double, minimum: Any?, maximum: Any?, path: String) throws {
        if let minimum = minimum as? NSNumber, value < minimum.doubleValue { throw Violation("\(path): below provider minimum") }
        if let maximum = maximum as? NSNumber, value > maximum.doubleValue { throw Violation("\(path): above provider maximum") }
    }

    private func awsOperation(_ name: String) throws -> [String: Any] {
        try XCTUnwrap((document["operations"] as? [String: [String: Any]])?[name])
    }

    func awsResponse(_ operation: String, _ payload: [String: Any]) throws -> String {
        let model = try awsOperation(operation)
        let shape = try XCTUnwrap((model["output"] as? [String: String])?["shape"])
        // Botocore's bounds are request-validation traits: ResourceKeys, for example, has min=1 for a
        // request but is reused for the documented empty unprocessedResourceKeys response. Response fixtures
        // still check types, required members, enums and wire names, without misapplying input bounds.
        try validate(payload, schema: ["$ref": shape], requestBounds: false)
        if (document["metadata"] as? [String: Any])?["protocol"] as? String == "ec2" {
            // Generate XML from the SDK model's wire names, rather than hand-writing XML that could repeat an adapter bug.
            return "<\(operation)Response>" + (try xml(payload, shape: shape)) + "</\(operation)Response>"
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
    }

    private func xml(_ value: Any, shape name: String) throws -> String {
        let shape = try XCTUnwrap((document["shapes"] as? [String: [String: Any]])?[name])
        switch shape["type"] as? String {
        case "structure":
            let members = shape["members"] as! [String: [String: Any]]
            return try (value as! [String: Any]).keys.sorted().map { key in
                let member = members[key]!, wire = member["locationName"] as? String ?? key
                return "<\(wire)>" + (try xml((value as! [String: Any])[key]!, shape: member["shape"] as! String)) + "</\(wire)>"
            }.joined()
        case "list":
            let member = shape["member"] as! [String: Any], wire = member["locationName"] as? String ?? "item"
            return try (value as! [Any]).map { "<\(wire)>" + (try xml($0, shape: member["shape"] as! String)) + "</\(wire)>" }.joined()
        default:
            return String(describing: value).replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
    }

    func validateAWSRequest(_ request: URLRequest, operation: String) throws {
        let model = try awsOperation(operation), metadata = document["metadata"] as! [String: Any]
        let endpoint = metadata["endpointPrefix"] as! String
        guard request.url?.host?.hasPrefix(endpoint + ".") == true, request.url?.host?.hasSuffix(".amazonaws.com") == true,
              (request.url?.path.isEmpty == true ? "/" : request.url?.path) == (model["http"] as? [String: Any])?["requestUri"] as? String else { throw Violation("Wrong AWS endpoint or path") }
        let shape = (model["input"] as! [String: String])["shape"]!
        if metadata["protocol"] as? String == "ec2" {
            // AWS documents GET as well as POST for EC2 Query, although SDK models choose POST.
            // https://docs.aws.amazon.com/AWSEC2/latest/APIReference/Query-Requests.html
            guard ["GET", "POST"].contains(request.httpMethod ?? "") else { throw Violation("Wrong EC2 method") }
            var fields = request.httpMethod == "GET" ? queryItems(request) : formItems(request)
            guard fields.removeValue(forKey: "Action") == operation,
                  fields.removeValue(forKey: "Version") == metadata["apiVersion"] as? String else { throw Violation("Wrong EC2 operation or version") }
            let logical = try queryObject(shape: shape, fields: &fields)
            guard fields.isEmpty else { throw Violation("Unmodelled EC2 parameters: \(fields.keys.sorted())") }
            try validate(logical, schema: ["$ref": shape])
        } else {
            guard request.httpMethod == (model["http"] as? [String: String])?["method"],
                  request.value(forHTTPHeaderField: "X-Amz-Target") == "\(metadata["targetPrefix"]!).\(operation)",
                  request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/x-amz-json-\(metadata["jsonVersion"]!)") == true else {
                throw Violation("Wrong AWS JSON method, target or content type")
            }
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data())
            try validate(body, schema: ["$ref": shape])
        }
    }

    private func queryObject(shape name: String, fields: inout [String: String], prefix: String = "") throws -> Any {
        let shape = try XCTUnwrap((document["shapes"] as? [String: [String: Any]])?[name])
        switch shape["type"] as? String {
        case "structure":
            var result: [String: Any] = [:]
            for (key, member) in shape["members"] as? [String: [String: Any]] ?? [:] {
                // EC2Serializer capitalizes locationName on input only; queryName overrides it. Response XML
                // uses locationName verbatim. See botocore/serialize.py at the fixture's pinned revision.
                let location = member["locationName"] as? String
                let name = member["queryName"] as? String
                    ?? location.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? key
                let wire = (prefix.isEmpty ? "" : prefix + ".") + name
                if fields.keys.contains(where: { $0 == wire || $0.hasPrefix(wire + ".") }) {
                    result[key] = try queryObject(shape: member["shape"] as! String, fields: &fields, prefix: wire)
                }
            }
            return result
        case "list":
            var result: [Any] = [], index = 1
            let member = shape["member"] as! [String: Any]
            while fields.keys.contains(where: { $0 == "\(prefix).\(index)" || $0.hasPrefix("\(prefix).\(index).") }) {
                result.append(try queryObject(shape: member["shape"] as! String, fields: &fields, prefix: "\(prefix).\(index)"))
                index += 1
            }
            return result
        default:
            let text = try XCTUnwrap(fields.removeValue(forKey: prefix))
            switch shape["type"] as? String {
            case "integer", "long": return try XCTUnwrap(Int(text))
            case "boolean": return try XCTUnwrap(Bool(text))
            default: return text
            }
        }
    }

    func validateGoogleRequest(_ request: URLRequest) throws {
        let method = document["method"] as! [String: Any], parameters = method["parameters"] as! [String: [String: Any]]
        guard request.httpMethod == method["httpMethod"] as? String,
              request.url?.host == URL(string: document["rootUrl"] as! String)?.host, request.httpBody == nil else { throw Violation("Wrong Google endpoint, method or body") }
        let template = method["path"] as! String
        let pieces = template.components(separatedBy: "{+parent}")
        let path = request.url!.path
        guard pieces.count == 2, path.hasPrefix("/" + pieces[0]), path.hasSuffix(pieces[1]) else { throw Violation("Wrong Google method path") }
        let parent = String(path.dropFirst(pieces[0].count + 1).dropLast(pieces[1].count))
        try validate(parent, schema: parameters["parent"]!)
        for (name, parameter) in parameters where parameter["required"] as? Bool == true && parameter["location"] as? String == "query" {
            guard queryItems(request)[name] != nil else { throw Violation("Missing Google query parameter \(name)") }
        }
        for item in URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            guard let schema = parameters[item.name], schema["location"] as? String == "query" else { throw Violation("Unknown Google query parameter \(item.name)") }
            let text = item.value ?? ""
            let value: Any = schema["type"] as? String == "integer" ? try XCTUnwrap(Int(text)) : text
            try validate(value, schema: schema, path: item.name)
        }
    }

    func validateGoogleResponse(_ payload: [String: Any]) throws {
        try validate(payload, schema: (document["method"] as! [String: Any])["response"] as! [String: Any])
    }

    func validateAzureRequest(_ request: URLRequest) throws {
        let paths = document["paths"] as! [String: [String: Any]]
        guard request.url?.host == document["host"] as? String,
              let path = request.url?.path, paths[path] != nil, request.httpMethod == "POST",
              queryItems(request)["api-version"] == (document["info"] as! [String: Any])["version"] as? String,
              request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/json") == true else { throw Violation("Wrong Azure endpoint, method, version or content type") }
        let operation = paths[path]!["post"] as! [String: Any]
        let parameter = (operation["parameters"] as! [[String: Any]]).first { $0["in"] as? String == "body" }!
        try validate(JSONSerialization.jsonObject(with: request.httpBody!), schema: parameter["schema"] as! [String: Any])
    }

    func validateAzureResponse(_ payload: [String: Any]) throws {
        let path = (document["paths"] as! [String: [String: Any]]).values.first!
        let operation = path["post"] as! [String: Any]
        let response = (operation["responses"] as! [String: [String: Any]])["200"]!
        try validate(payload, schema: response["schema"] as! [String: Any])
    }

    // MARK: OpenAPI

    /// The path every operation's path follows, from OpenAPI 2's basePath or the first of OpenAPI 3's servers.
    private var openAPIBasePath: String {
        let server = ((document["servers"] as? [[String: Any]])?.first?["url"] as? String)
            .flatMap { URL(string: $0.replacingOccurrences(of: "{", with: "%7B").replacingOccurrences(of: "}", with: "%7D")) }
        return (document["basePath"] as? String ?? server?.path ?? "").removingPercentEncoding ?? ""
    }

    /// The operation an OpenAPI 2 or 3 document gives for the request's method and path, the path read after the
    /// document's own base path, with its path-level parameters.
    private func openAPIOperation(_ request: URLRequest) throws -> (operation: [String: Any], parameters: [[String: Any]]) {
        guard let paths = document["paths"] as? [String: [String: Any]] else { throw Violation("Not an OpenAPI document") }
        let requestPath = request.url?.path ?? ""
        func pattern(_ template: String) -> String {
            "^" + NSRegularExpression.escapedPattern(for: openAPIBasePath + template)
                .replacingOccurrences(of: #"\\\{[^}]+\\\}"#, with: "[^/]+", options: .regularExpression) + "/?$"
        }
        let method = (request.httpMethod ?? "GET").lowercased()
        // A literal path wins over a template that also matches, as OpenAPI says.
        let matches = paths.keys.filter { requestPath.range(of: pattern($0), options: .regularExpression) != nil }
            .sorted { $0.filter { $0 == "{" }.count < $1.filter { $0 == "{" }.count }
        guard let template = matches.first(where: { paths[$0]?[method] != nil }) else {
            throw Violation("\(method.uppercased()) \(requestPath) is not an operation in the provider's document")
        }
        let item = paths[template]!
        let operation = item[method] as! [String: Any]
        let parameters = ((item["parameters"] as? [[String: Any]] ?? []) + (operation["parameters"] as? [[String: Any]] ?? [])).map(resolved)
        return (operation, parameters)
    }

    /// The request's method and path are an operation of the document; every query parameter it sends is one the
    /// operation takes, with a value its schema allows; every required one is sent; and a JSON body fits the schema.
    func validateOpenAPIRequest(_ request: URLRequest) throws {
        let (operation, parameters) = try openAPIOperation(request)
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let declared = parameters.filter { $0["in"] as? String == "query" }
        for parameter in declared where parameter["required"] as? Bool == true {
            guard query.contains(where: { $0.name == parameter["name"] as? String }) else { throw Violation("Missing query parameter \(parameter["name"] ?? "?")") }
        }
        for item in query {
            // OpenAPI 2 puts the schema on the parameter itself, 3 under `schema`; a deepObject's keys come as name[key].
            let name = item.name.components(separatedBy: "[").first!
            guard let parameter = declared.first(where: { $0["name"] as? String == item.name || $0["name"] as? String == name }) else {
                throw Violation("Unknown query parameter \(item.name)")
            }
            let schema = resolved(parameter["schema"] as? [String: Any] ?? parameter)
            guard item.name == name else { continue }
            let text = item.value ?? ""
            func typed(_ text: String, _ schema: [String: Any]) -> Any {
                switch schema["type"] as? String {
                case "integer": return Int(text).map { $0 as Any } ?? text
                case "number": return Double(text).map { $0 as Any } ?? text
                case "boolean": return Bool(text).map { $0 as Any } ?? text
                default: return text
                }
            }
            if schema["type"] as? String == "array" {
                let items = resolved(schema["items"] as? [String: Any] ?? [:])
                for piece in text.split(separator: ",", omittingEmptySubsequences: false) {
                    try validate(typed(String(piece), items), schema: items, path: item.name)
                }
            } else {
                try validate(typed(text, schema), schema: schema, path: item.name)
            }
        }
        let bodySchema = ((resolved(operation["requestBody"] as? [String: Any] ?? [:])["content"] as? [String: [String: Any]])?
            .first { $0.key.contains("json") }?.value["schema"] as? [String: Any])
            ?? parameters.first { $0["in"] as? String == "body" }?["schema"] as? [String: Any]
        if let body = request.httpBody, !body.isEmpty {
            guard let bodySchema else { throw Violation("The provider's operation takes no JSON body") }
            try validate(JSONSerialization.jsonObject(with: body), schema: bodySchema, path: "body")
        } else if (resolved(operation["requestBody"] as? [String: Any] ?? [:]))["required"] as? Bool == true {
            throw Violation("The provider's operation requires a body")
        }
    }

    /// A response body for the request, checked against what the document says the operation answers with that status,
    /// and returned as text for a fake service to give.
    func openAPIResponse(for request: URLRequest, status: Int = 200, _ payload: Any) throws -> String {
        let (operation, _) = try openAPIOperation(request)
        guard let responses = operation["responses"] as? [String: Any] else { throw Violation("The provider documents no answers") }
        guard let documented = (responses[String(status)] ?? responses["\(status / 100)XX"] ?? responses["default"]) as? [String: Any] else {
            throw Violation("The provider documents no \(status) answer")
        }
        let response = resolved(documented)
        let schema = (response["content"] as? [String: [String: Any]])?.first { $0.key.contains("json") }?.value["schema"] as? [String: Any]
            ?? response["schema"] as? [String: Any]
        guard let schema else { throw Violation("The provider documents no JSON body for \(status)") }
        try validate(payload, schema: schema, requestBounds: false)
        return String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
    }

    /// As `openAPIResponse(for:)`, for the operation at `path`, written as it follows the document's base path, such as
    /// `/issue/OPS-12`; for a fake service's answer set up before the adapter sends anything.
    func openAPIResponse(_ method: String, _ path: String, status: Int = 200, _ payload: Any) throws -> String {
        var request = URLRequest(url: URL(string: "https://contract.invalid" + openAPIBasePath + path)!)
        request.httpMethod = method
        return try openAPIResponse(for: request, status: status, payload)
    }
}
