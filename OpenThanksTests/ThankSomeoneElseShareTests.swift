import XCTest

/// Post-send share screens (`appreciation_share_screen_viewed`) should offer a
/// secondary “Thank someone else” action that opens a blank composer.
final class ThankSomeoneElseShareTests: XCTestCase {
    func testShareScreensKeepExistingActionsAndAddThankSomeoneElse() throws {
        let success = try repoSource("OpenThanks/Views/Compose/ComposeView.swift")
        let deliver = try repoSource("OpenThanks/Views/Compose/DeliverAppreciationView.swift")

        for source in [success, deliver] {
            XCTAssertTrue(source.contains("title: \"Text Message\""))
            XCTAssertTrue(source.contains("title: \"WhatsApp\""))
            XCTAssertTrue(source.contains("title: \"Share\""))
            XCTAssertTrue(source.contains("title: \"Edit Appreciation\""))
            XCTAssertTrue(source.contains("Text(\"Done\")"))
            XCTAssertEqual(
                source.components(separatedBy: "title: \"Thank someone else\"").count - 1,
                1,
                "each post-send share screen should offer Thank someone else once"
            )
            XCTAssertTrue(source.contains("appreciationShareThankSomeoneElseTapped"))
        }
    }

    func testFreshComposeClearsRecipientAndMessageWithoutUpdatingTheSentNote() throws {
        let source = try repoSource("OpenThanks/Views/Compose/ComposeView.swift")
        let start = try functionBody("startFreshComposeAfterShare", in: source)
        XCTAssertTrue(start.contains("startedFreshComposeAfterShare = true"))
        XCTAssertTrue(start.contains("reset()"))
        XCTAssertTrue(start.contains("didPrefill") || source.contains("didPrefill = true"))

        let reset = try functionBody("reset", in: source)
        XCTAssertTrue(reset.contains("recipient = \"\""))
        XCTAssertTrue(reset.contains("message = \"\""))
        XCTAssertTrue(reset.contains("linkedRecipient = nil"))
        XCTAssertTrue(reset.contains("created = nil"))
        XCTAssertTrue(reset.contains("sent = false"))
        XCTAssertTrue(reset.contains("didPrefill = true"))

        XCTAssertTrue(
            source.contains("if startedFreshComposeAfterShare { return activeEditing }"),
            "fresh compose must ignore the incoming editing note so save creates"
        )
        XCTAssertTrue(source.contains("onThankSomeoneElse: { startFreshComposeAfterShare() }"))
    }

    func testThankSomeoneElseUsesADedicatedAnalyticsEvent() throws {
        let source = try repoSource("OpenThanks/Services/Analytics.swift")
        XCTAssertTrue(source.contains("appreciation_share_thank_someone_else_tapped"))
        let body = try functionBody("appreciationShareThankSomeoneElseTapped", in: source)
        XCTAssertTrue(body.contains("thank_someone_else"))
        XCTAssertTrue(body.contains("Thank someone else"))
        XCTAssertFalse(body.contains("message"))
    }
}

private func repoSource(_ relative: String) throws -> String {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent(relative)
    return try String(contentsOf: url, encoding: .utf8)
}

private func functionBody(_ name: String, in source: String) throws -> String {
    let marker = "func \(name)("
    guard let start = source.range(of: marker),
          let brace = source[start.upperBound...].firstIndex(of: "{")
    else {
        throw ThankSomeoneElseShareMissing(name)
    }
    var depth = 0
    var index = brace
    while index < source.endIndex {
        let character = source[index]
        if character == "{" { depth += 1 }
        if character == "}" {
            depth -= 1
            if depth == 0 {
                return String(source[source.index(after: brace)..<index])
            }
        }
        index = source.index(after: index)
    }
    throw ThankSomeoneElseShareMissing("brace")
}

private struct ThankSomeoneElseShareMissing: Error, CustomStringConvertible {
    let name: String
    init(_ name: String) { self.name = name }
    var description: String { "Missing \(name)" }
}
