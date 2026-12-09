import XCTest
#if canImport(CampaignPrompt)
@testable import CampaignPrompt
#else
@testable import OpenThanks
#endif

final class CampaignPromptCardTests: XCTestCase {
    private let ask = "Thank a mentor who told you the truth and stayed in your corner afterward."

    func testTapEventFiresForTheSingleSendAction() {
        XCTAssertEqual(CampaignPromptCardModel.tapEvent, "campaign_prompt_tapped")
        XCTAssertTrue(CampaignPromptCardModel.recordsTap(.send))
    }

    func testCardUsesRemoteAskAndOmitsALocalButtonWhenCTAIsMissing() {
        let card = CampaignPromptCardModel.content(
            feedTitle: "30 Days of Thanks: Who Shaped You?",
            day: 5,
            theme: "A mentor",
            prompt: ask,
            promptCTA: nil,
            feedCTA: "  ",
            configCTA: nil,
            daysSent: 2,
            totalDays: 30
        )

        XCTAssertEqual(card?.ask, ask)
        XCTAssertEqual(card?.theme, "A mentor")
        XCTAssertEqual(card?.eyebrow, "30 Days of Thanks: Who Shaped You? · Day 5")
        XCTAssertEqual(card?.progress, "2 of 30")
        XCTAssertNil(card?.buttonTitle)
        let visible = [
            card?.eyebrow,
            card?.theme,
            card?.ask,
            card?.buttonTitle,
            card?.progress,
        ].compactMap { $0 }.joined(separator: "\n")
        XCTAssertFalse(visible.contains("Thank someone"))
        XCTAssertFalse(visible.localizedCaseInsensitiveContains("watch"))
    }

    func testButtonTitleComesFromPromptThenFeedThenAppConfig() {
        XCTAssertEqual(
            CampaignPromptCardModel.buttonTitle(
                promptCTA: " Send ",
                feedCTA: "Feed",
                configCTA: "Config"
            ),
            "Send"
        )
        XCTAssertEqual(
            CampaignPromptCardModel.buttonTitle(
                promptCTA: " ",
                feedCTA: "Send today's note",
                configCTA: "Config"
            ),
            "Send today's note"
        )
        XCTAssertEqual(
            CampaignPromptCardModel.buttonTitle(
                promptCTA: nil,
                feedCTA: nil,
                configCTA: "Send"
            ),
            "Send"
        )
        XCTAssertNil(
            CampaignPromptCardModel.buttonTitle(
                promptCTA: nil,
                feedCTA: "",
                configCTA: " \n "
            )
        )
    }

    func testMissingRemoteTitleIsNotReplacedWithLocalCampaignCopy() {
        let card = CampaignPromptCardModel.content(
            feedTitle: "  ",
            day: 5,
            theme: nil,
            prompt: ask,
            promptCTA: nil,
            feedCTA: nil,
            configCTA: "Send",
            daysSent: nil,
            totalDays: 30
        )
        XCTAssertNil(card?.eyebrow)
        XCTAssertNil(card?.progress)
        XCTAssertEqual(card?.buttonTitle, "Send")
        XCTAssertEqual(card?.accessibilityLabel, "\(ask), Send")
        XCTAssertFalse((card?.accessibilityLabel ?? "").contains("Thank someone"))
        XCTAssertFalse((card?.accessibilityLabel ?? "").contains("30 Days of Thanks"))
    }

    func testDuplicateThemeIsHiddenAndEmptyAskShowsNothing() {
        let same = CampaignPromptCardModel.content(
            feedTitle: "Remote title",
            day: 1,
            theme: ask,
            prompt: "  \(ask)  ",
            promptCTA: nil,
            feedCTA: nil,
            configCTA: nil,
            daysSent: 0,
            totalDays: 30
        )
        XCTAssertNil(same?.theme)
        XCTAssertEqual(same?.ask, ask)
        XCTAssertNil(
            CampaignPromptCardModel.content(
                feedTitle: "Remote title",
                day: 1,
                theme: "A mentor",
                prompt: "   ",
                promptCTA: "Send",
                feedCTA: nil,
                configCTA: nil,
                daysSent: 1,
                totalDays: 30
            )
        )
    }

    #if !canImport(CampaignPrompt)
    func testFeedDecodesRemoteCTAWithoutALocalTitleFallback() throws {
        let json = """
        {
          "id": "november-2026",
          "start": "2026-11-01",
          "end": "2026-11-30",
          "timezone": "America/New_York",
          "cta": " Send ",
          "prompts": [
            {
              "day": 5,
              "date": "2026-11-05",
              "theme": "A mentor",
              "prompt": "Thank a mentor who told you the truth.",
              "cta": "Send this note"
            }
          ]
        }
        """.data(using: .utf8)!

        let feed = try JSONDecoder().decode(CampaignFeed.self, from: json)
        XCTAssertEqual(feed.title, "")
        XCTAssertEqual(feed.cta, "Send")
        XCTAssertEqual(feed.prompts.first?.cta, "Send this note")
        XCTAssertNotEqual(feed.title, CampaignFeed.cardTitle)

        let card = CampaignPromptCardModel.content(
            feedTitle: feed.title,
            day: feed.prompts[0].day,
            theme: feed.prompts[0].theme,
            prompt: feed.prompts[0].prompt,
            promptCTA: feed.prompts[0].cta,
            feedCTA: feed.cta,
            configCTA: nil,
            daysSent: nil,
            totalDays: feed.inclusiveDayCount
        )
        XCTAssertEqual(card?.buttonTitle, "Send this note")
        XCTAssertNil(card?.eyebrow)
    }
    #endif

    func testSixFor2026AskNamesAPersonAndOpensWithOneAction() {
        let seed = SixFor2026PromptSeed(
            day: 2,
            theme: " Someone who made you laugh ",
            prompt: " Thank someone who made you laugh this year — a real laugh, on a day that needed it. "
        )
        let card = SixFor2026HomePrompt.content(seed: seed, counted: 2, total: 6)
        XCTAssertEqual(card?.person, "Someone who made you laugh")
        XCTAssertEqual(card?.detail, "Thank someone who made you laugh this year — a real laugh, on a day that needed it.")
        XCTAssertEqual(card?.progress, "2 of 6")
        XCTAssertEqual(card?.actionTitle, "Thank someone now")
        XCTAssertEqual(card?.dismissTitle, "Not today")
        XCTAssertEqual(card?.promptDay, 2)
        XCTAssertEqual(CampaignPromptCardModel.tapEvent, "campaign_prompt_tapped")

        let chrome = [
            card?.eyebrow,
            card?.progress,
            card?.actionTitle,
            card?.dismissTitle,
        ].compactMap { $0 }.joined(separator: "\n")
        for banned in ["watch", "slot", "counted", "pending", "Thank them"] {
            XCTAssertFalse(chrome.localizedCaseInsensitiveContains(banned), chrome)
        }

        let repeated = SixFor2026HomePrompt.content(
            seed: SixFor2026PromptSeed(day: 1, theme: seed.prompt, prompt: seed.prompt),
            counted: 0,
            total: 6
        )
        XCTAssertEqual(repeated?.detail, "")
        XCTAssertEqual(repeated?.progress, "0 of 6")
        XCTAssertNil(SixFor2026HomePrompt.content(
            seed: SixFor2026PromptSeed(day: 1, theme: "A friend", prompt: "  "),
            counted: 0,
            total: 6
        ))
    }

    func testSixFor2026PersonChangesWithTheCalendarDay() {
        let prompts = (1...6).map { day in
            SixFor2026PromptSeed(day: day, theme: "Person \(day)", prompt: "Thank person \(day).")
        }
        XCTAssertEqual(SixFor2026HomePrompt.seed(onYMD: "2026-12-01", prompts: prompts)?.day, 1)
        XCTAssertEqual(SixFor2026HomePrompt.seed(onYMD: "2026-12-06", prompts: prompts)?.day, 6)
        XCTAssertEqual(SixFor2026HomePrompt.seed(onYMD: "2026-12-07", prompts: prompts)?.day, 1)
        XCTAssertEqual(SixFor2026HomePrompt.seed(onYMD: "2026-12-08", prompts: prompts)?.theme, "Person 2")
        XCTAssertEqual(SixFor2026HomePrompt.seed(onYMD: "2026-12-31", prompts: prompts)?.day, 1)
        XCTAssertEqual(
            SixFor2026HomePrompt.seed(onYMD: "not-a-day", prompts: prompts.reversed())?.day,
            1
        )
        XCTAssertNil(SixFor2026HomePrompt.seed(onYMD: "2026-12-08", prompts: []))
    }

    func testSixFor2026HomeAskShowsOncePerDayUntilTheyStartOrFinish() {
        let fresh = SixFor2026HomePromptMemory()
        XCTAssertTrue(begin("2026-12-08", qualified: 2, sentToday: false, memory: fresh))
        XCTAssertFalse(begin("2026-12-08", qualified: 6, sentToday: false, memory: fresh))
        XCTAssertFalse(begin("2026-12-08", qualified: 1, sentToday: true, memory: fresh))
        XCTAssertFalse(begin("nope", qualified: 0, sentToday: false, memory: fresh))
        XCTAssertTrue(SixFor2026HomePromptGate.alreadySent(
            todayYMD: "2026-12-08",
            slotDays: ["2026-12-07", "2026-12-08"]
        ))
        XCTAssertFalse(SixFor2026HomePromptGate.alreadySent(
            todayYMD: "2026-12-08",
            slotDays: ["2026-12-07"]
        ))

        let name = "SixFor2026HomePromptTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }

        XCTAssertTrue(begin("2026-12-08", memory: SixFor2026HomePromptStore.load(from: defaults)))
        SixFor2026HomePromptStore.markShown("2026-12-08", in: defaults)
        XCTAssertFalse(begin("2026-12-08", memory: SixFor2026HomePromptStore.load(from: defaults)))
        XCTAssertTrue(begin("2026-12-09", memory: SixFor2026HomePromptStore.load(from: defaults)))

        SixFor2026HomePromptStore.markDismissed("2026-12-09", in: defaults)
        XCTAssertFalse(begin("2026-12-09", memory: SixFor2026HomePromptStore.load(from: defaults)))
        SixFor2026HomePromptStore.markStarted("2026-12-10", in: defaults)
        XCTAssertFalse(begin("2026-12-10", memory: SixFor2026HomePromptStore.load(from: defaults)))
        SixFor2026HomePromptStore.markShown("not a day", in: defaults)
        XCTAssertEqual(SixFor2026HomePromptStore.load(from: defaults).shownYMD, "2026-12-08")
    }

    private func begin(
        _ today: String,
        qualified: Int = 0,
        sentToday: Bool = false,
        memory: SixFor2026HomePromptMemory
    ) -> Bool {
        SixFor2026HomePromptGate.mayBegin(
            todayYMD: today,
            qualified: qualified,
            total: 6,
            alreadySentToday: sentToday,
            memory: memory
        )
    }
}
