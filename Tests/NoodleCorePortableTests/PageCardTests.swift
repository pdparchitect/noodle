import Foundation
import NoodleCore
import XCTest

final class PageCardTests: XCTestCase {
    private let page = URL(string: "https://example.com/news/today")!

    func testAPagesOwnTagsMakeItsCard() {
        let card = PageCard(html: """
        <html><head><title>Fallback</title>
        <META content='Tom &amp; Ada&#8217;s  \n news &#x2014; today' property="og:title">
        <meta name=twitter:title content="Other"><meta property="og:image" content="/pictures/a.jpg?w=2&amp;h=1">
        </head></html>
        """, at: page)
        XCTAssertEqual(card.title, "Tom & Ada’s news — today")
        XCTAssertEqual(card.picture?.absoluteString, "https://example.com/pictures/a.jpg?w=2&h=1")
    }

    func testAPageWithoutTagsHasItsTitleAndNoPicture() {
        let card = PageCard(html: "<title lang=en>\nJust &lt;this&gt; &unknown; AT&T\n</title>", at: page)
        XCTAssertEqual(card.title, "Just <this> &unknown; AT&T")
        XCTAssertNil(card.picture)
        XCTAssertNil(PageCard(html: "not a page", at: page).title)
    }

    func testAPictureOnThisComputerOrItsNetworkIsNeverFetched() {
        for picture in ["http://localhost/a.png", "http://192.168.1.4/a.png", "file:///etc/passwd", "http://user:secret@example.com/a.png"] {
            XCTAssertNil(PageCard(html: #"<meta property="og:image" content="\#(picture)">"#, at: page).picture, picture)
        }
    }
}
