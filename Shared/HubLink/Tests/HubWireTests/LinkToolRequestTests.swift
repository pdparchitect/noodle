// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import XCTest

final class LinkToolRequestTests: XCTestCase {
    func testOldReadersSeeOrdinaryMessageAndNewReadersAcceptOldMessages() throws {
        struct Legacy: Decodable { let body: String }
        let request = LinkToolRequest(id: UUID(), botID: UUID(), conversationID: UUID(), catalogueID: "service", name: "Service",
                                      summary: "Updates", iconName: "service", reason: "Read changes", createdAt: Date(),
                                      expiresAt: Date().addingTimeInterval(86400), state: .waiting)
        var message = LinkMessage(id: request.id, conversationID: request.conversationID, author: .bot(request.botID),
                                  body: "Please connect Service. Read changes", createdAt: request.createdAt,
                                  delivered: true, toolRequest: request)
        let data = try JSONEncoder().encode(message)
        XCTAssertEqual(try JSONDecoder().decode(Legacy.self, from: data).body, message.body)
        XCTAssertEqual(try JSONDecoder().decode(LinkMessage.self, from: data), message)
        message.toolRequest = nil
        XCTAssertNil(try JSONDecoder().decode(LinkMessage.self, from: JSONEncoder().encode(message)).toolRequest)
        let decline = LinkRequest.answerToolRequest(botID: request.botID, requestID: request.id, connectionID: nil)
        guard case .answerToolRequest(request.botID, request.id, nil) = try JSONDecoder().decode(LinkRequest.self, from: JSONEncoder().encode(decline))
        else { return XCTFail("Not Now must round trip") }
    }
}
