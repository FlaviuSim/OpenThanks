import XCTest

/// Guest launch emits `.initialSession` with a nil session. That must not
/// call `Analytics.reset()` — setup() has already captured Application
/// Installed / app_opened on the current anonymous id. Reset only when the
/// user signs out or deletes the account.
final class AnalyticsAuthResetTests: XCTestCase {
    func testNilInitialSessionDoesNotResetAnalytics() throws {
        let source = try repoSource("OpenThanks/Services/AuthService.swift")
        let listener = try authStateSwitch(in: source)

        let initial = try caseBody(
            starting: "case .initialSession, .signedIn, .tokenRefreshed, .userUpdated:",
            in: listener
        )
        let branches = initial.components(separatedBy: "} else {")
        XCTAssertEqual(branches.count, 2)
        let nilSession = branches[1]
        XCTAssertFalse(
            nilSession.contains("Analytics.reset()"),
            "a nil initial session is a guest launch, not a sign-out"
        )
        XCTAssertTrue(nilSession.contains("self.state = .signedOut"))
        XCTAssertTrue(branches[0].contains("loadOrCreateProfile("))

        let signedOut = try caseBody(starting: "case .signedOut, .userDeleted:", in: listener)
        XCTAssertEqual(signedOut.components(separatedBy: "Analytics.reset()").count - 1, 1)

        XCTAssertEqual(source.components(separatedBy: "Analytics.reset()").count - 1, 2)
    }

    func testSignOutAndAccountDeletionStillReset() throws {
        let source = try repoSource("OpenThanks/Services/AuthService.swift")

        let signOut = try functionBody("signOut", in: source)
        guard let reset = signOut.range(of: "Analytics.reset()"),
              let remote = signOut.range(of: "supabase.auth.signOut")
        else {
            XCTFail("signOut must reset analytics and then clear the session")
            return
        }
        XCTAssertLessThan(reset.lowerBound, remote.lowerBound)

        let deleteAccount = try functionBody("deleteAccount", in: source)
        XCTAssertTrue(deleteAccount.contains("await signOut()"))
        XCTAssertFalse(
            deleteAccount.contains("Analytics.reset()"),
            "account deletion resets through signOut()"
        )
    }

    func testIdentifyOnSignInAndLaunchStays() throws {
        let source = try repoSource("OpenThanks/Services/AuthService.swift")

        let signedIn = try functionBody("handleAuthSuccess", in: source)
        XCTAssertTrue(signedIn.contains("Analytics.identify(userId: session.user.id"))

        let launch = try functionBody("loadOrCreateProfile", in: source)
        XCTAssertEqual(launch.components(separatedBy: "Analytics.identify(").count - 1, 2)
        XCTAssertFalse(launch.contains("Analytics.reset()"))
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
        throw AnalyticsAuthResetMissing(name)
    }
    return try braceBody(opening: brace, in: source)
}

private func authStateSwitch(in source: String) throws -> String {
    let marker = "for await (event, session) in supabase.auth.authStateChanges"
    guard let loop = source.range(of: marker),
          let switchStart = source[loop.upperBound...].range(of: "switch event {")
    else {
        throw AnalyticsAuthResetMissing("authStateChanges switch")
    }
    let brace = switchStart.upperBound
    let previous = source.index(before: brace)
    guard source[previous] == "{" else {
        throw AnalyticsAuthResetMissing("authStateChanges switch brace")
    }
    return try braceBody(opening: previous, in: source)
}

private func caseBody(starting marker: String, in source: String) throws -> String {
    guard let start = source.range(of: marker) else {
        throw AnalyticsAuthResetMissing(marker)
    }
    var index = start.upperBound
    var depth = 0
    while index < source.endIndex {
        let character = source[index]
        if character == "{" { depth += 1 }
        if character == "}" { depth -= 1 }
        if depth == 0, character == "\n" {
            let next = source.index(after: index)
            let lineEnd = source[next...].firstIndex(of: "\n") ?? source.endIndex
            let line = source[next..<lineEnd].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("case ") || line.hasPrefix("default:") {
                return String(source[start.upperBound..<index])
            }
        }
        index = source.index(after: index)
    }
    throw AnalyticsAuthResetMissing(marker)
}

private func braceBody(opening brace: String.Index, in source: String) throws -> String {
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
    throw AnalyticsAuthResetMissing("brace")
}

private struct AnalyticsAuthResetMissing: Error, CustomStringConvertible {
    let name: String
    init(_ name: String) { self.name = name }
    var description: String { "Missing \(name)" }
}
