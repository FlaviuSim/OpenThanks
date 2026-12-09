import XCTest
#if canImport(PostAcceptPrompt)
@testable import PostAcceptPrompt
#if canImport(CampaignWindow)
@testable import CampaignWindow
#endif
#else
@testable import OpenThanks
#endif

/// December card on the post-accept sheet: copy, and the Six for '26 feed window.
final class SixFor2026PayItForwardTests: XCTestCase {
    private var eastern: TimeZone { TimeZone(identifier: "America/New_York")! }

    private func easternDate(
        year: Int = 2026,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int = 0
    ) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = eastern
        return calendar.date(from: DateComponents(
            timeZone: eastern,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        ))!
    }

    private func inShippedWindow(_ date: Date) -> Bool {
        CampaignDayWindow.contains(
            date: date,
            start: "2026-12-01",
            end: "2026-12-31",
            timeZone: eastern
        )
    }

    func testCopyIsTheDecemberAskWithoutPrizesOrWatch() {
        XCTAssertEqual(SixFor2026PayItForwardCopy.title, "Someone who made your year.")
        XCTAssertEqual(
            SixFor2026PayItForwardCopy.body,
            "Six people, on six different days in December. They need to accept publicly."
        )
        XCTAssertEqual(SixFor2026PayItForwardCopy.cta, "Thank someone now")
        XCTAssertEqual(
            SixFor2026PayItForwardCopy.headline(person: " Someone who had your back "),
            "Someone who had your back"
        )
        XCTAssertEqual(SixFor2026PayItForwardCopy.headline(person: "  "), SixFor2026PayItForwardCopy.title)
        XCTAssertEqual(SixFor2026PayItForwardCopy.progress(counted: 2, total: 6), "2 of 6")
        XCTAssertEqual(SixFor2026PayItForwardCopy.progress(counted: 9, total: 6), "6 of 6")
        XCTAssertEqual(
            SixFor2026PayItForwardCopy.analyticsSource,
            "pay_it_forward_six_for_2026"
        )

        let visible = [
            SixFor2026PayItForwardCopy.title,
            SixFor2026PayItForwardCopy.body,
            SixFor2026PayItForwardCopy.cta,
        ].joined(separator: "\n")
        for banned in ["prize", "watch", "apple", "donation", "charity", "$600", "payout", "giveaway"] {
            XCTAssertFalse(
                visible.localizedCaseInsensitiveContains(banned),
                "card copy should not mention \(banned)"
            )
        }
        XCTAssertTrue(visible.localizedCaseInsensitiveContains("accept publicly"))
    }

    func testShippedWindowIsDecemberFirstThroughThirtyFirstEastern() {
        XCTAssertTrue(inShippedWindow(easternDate(month: 12, day: 1, hour: 0, minute: 0)))
        XCTAssertTrue(inShippedWindow(easternDate(month: 12, day: 15, hour: 12)))
        XCTAssertTrue(inShippedWindow(easternDate(month: 12, day: 31, hour: 23, minute: 59)))

        XCTAssertFalse(inShippedWindow(easternDate(month: 11, day: 30, hour: 23, minute: 59)))
        XCTAssertFalse(inShippedWindow(easternDate(year: 2027, month: 1, day: 1, hour: 0, minute: 0)))
        // 9:30 p.m. Pacific on Nov 30 is December 1 in New York.
        XCTAssertTrue(inShippedWindow(date(pacificHour: 21, minute: 30, month: 11, day: 30)))
        XCTAssertFalse(inShippedWindow(date(pacificHour: 20, minute: 59, month: 11, day: 30)))
    }

    func testWindowHonorsTheFeedEndInsteadOfEveryDecemberDay() {
        let dec16 = easternDate(month: 12, day: 16, hour: 12)
        XCTAssertFalse(
            CampaignDayWindow.contains(
                date: dec16,
                start: "2026-12-01",
                end: "2026-12-15",
                timeZone: eastern
            )
        )
        XCTAssertTrue(inShippedWindow(dec16))
    }

    #if !canImport(PostAcceptPrompt)
    func testFeedContainsUsesThatWindowAndTheCardRequiresSixFor2026() {
        XCTAssertEqual(SixFor2026PayItForwardCopy.cta, "Thank someone now")
        XCTAssertEqual(SixFor2026HomePrompt.actionTitle, SixFor2026PayItForwardCopy.cta)
        let six = makeFeed(
            id: CampaignFeed.sixFor2026ID,
            start: "2026-12-01",
            end: "2026-12-31"
        )
        let december = easternDate(month: 12, day: 15, hour: 12)
        XCTAssertTrue(six.isSixFor2026)
        XCTAssertTrue(six.contains(december))
        XCTAssertEqual(six.ymd(for: december), "2026-12-15")
        XCTAssertFalse(six.contains(easternDate(month: 11, day: 30, hour: 23, minute: 59)))
        XCTAssertFalse(six.contains(easternDate(year: 2027, month: 1, day: 1, hour: 0, minute: 1)))

        let november = makeFeed(
            id: CampaignFeed.november2026ID,
            start: "2026-11-01",
            end: "2026-11-30"
        )
        XCTAssertFalse(november.isSixFor2026)
        XCTAssertFalse(november.contains(december))
    }

    private func makeFeed(id: String, start: String, end: String) -> CampaignFeed {
        CampaignFeed(
            id: id,
            title: "Test",
            start: start,
            end: end,
            timezone: CampaignFeed.fallbackTimeZoneID,
            prompts: [
                CampaignPrompt(
                    day: 1,
                    date: start,
                    theme: nil,
                    prompt: "Thank someone.",
                    example: nil,
                    cta: nil
                ),
            ]
        )
    }
    #endif

    /// Clock time in America/Los_Angeles, so Eastern-day boundaries stay explicit.
    private func date(pacificHour: Int, minute: Int, month: Int, day: Int) -> Date {
        let pacific = TimeZone(identifier: "America/Los_Angeles")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = pacific
        return calendar.date(from: DateComponents(
            timeZone: pacific,
            year: 2026,
            month: month,
            day: day,
            hour: pacificHour,
            minute: minute
        ))!
    }
}
