import Foundation

/// Home campaign card built only from the remote feed and `app_config`.
///
/// The card is one Send control. Tapping the ask and tapping the remote CTA
/// are the same action, so both record `campaign_prompt_tapped`. There is no
/// local campaign sentence and no local button label.
struct CampaignPromptCardContent: Equatable, Sendable {
    var eyebrow: String?
    var theme: String?
    var ask: String
    /// Remote CTA. Nil when the feed and `app_config` omitted it — the ask is the button.
    var buttonTitle: String?
    var progress: String?

    var accessibilityLabel: String {
        [ask, buttonTitle, progress].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

enum CampaignPromptTap: Equatable {
    /// The only control on the home campaign card.
    case send
}

enum CampaignPromptCardModel {
    /// PostHog event for `CampaignPromptTap.send`.
    static let tapEvent = "campaign_prompt_tapped"

    /// JSON key on the campaign feed, a prompt, and `app_config.competition`.
    static let ctaKey = "cta"

    static func recordsTap(_ action: CampaignPromptTap) -> Bool {
        switch action {
        case .send:
            return true
        }
    }

    /// Empty and whitespace-only remote labels are omitted. Never replaced locally.
    static func normalizeLabel(_ raw: String?) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Prompt CTA, then feed CTA, then `app_config`. First non-empty wins.
    static func buttonTitle(promptCTA: String?, feedCTA: String?, configCTA: String?) -> String? {
        for candidate in [promptCTA, feedCTA, configCTA] {
            if let label = normalizeLabel(candidate) {
                return label
            }
        }
        return nil
    }

    /// Nil when the remote ask is empty, so the card is not shown with local copy.
    static func content(
        feedTitle: String?,
        day: Int,
        theme: String?,
        prompt: String,
        promptCTA: String?,
        feedCTA: String?,
        configCTA: String?,
        daysSent: Int?,
        totalDays: Int,
        dayNoun: String = "Day",
        pendingCount: Int? = nil
    ) -> CampaignPromptCardContent? {
        guard let ask = normalizeLabel(prompt) else { return nil }
        let title = normalizeLabel(feedTitle)
        let themeLine = normalizeLabel(theme).flatMap { line in
            line.caseInsensitiveCompare(ask) == .orderedSame ? nil : line
        }
        let progress: String? = daysSent.map { counted in
            // Six for '26 passes pendingCount (even 0) so we can say "counted".
            if let pendingCount {
                var line = "\(counted) of \(totalDays) counted"
                if pendingCount > 0 {
                    line += " · \(pendingCount) pending"
                }
                return line
            }
            return "\(counted) of \(totalDays)"
        }
        let noun = normalizeLabel(dayNoun) ?? "Day"
        return CampaignPromptCardContent(
            eyebrow: title.map { "\($0) · \(noun) \(day)" },
            theme: themeLine,
            ask: ask,
            buttonTitle: buttonTitle(promptCTA: promptCTA, feedCTA: feedCTA, configCTA: configCTA),
            progress: progress
        )
    }
}

/// One remote prompt reduced to the fields the daily Six for '26 ask needs.
struct SixFor2026PromptSeed: Equatable, Sendable {
    var day: Int
    var theme: String?
    var prompt: String
}

/// Home and post-accept copy for Six for '26.
///
/// The remote label ("Thank them") sat on a card that stayed up all month and
/// did not get taps. This ask names one kind of person, shows `2 of 6`, and
/// uses one local action that opens compose. The tap is still
/// `campaign_prompt_tapped` (and `six26_prompt_tapped` for this campaign).
struct SixFor2026HomePromptContent: Equatable, Sendable {
    var eyebrow: String
    var person: String
    var detail: String
    var progress: String
    var actionTitle: String
    var dismissTitle: String
    var promptDay: Int

    var accessibilityLabel: String {
        [eyebrow, progress, person, detail, actionTitle]
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }
}

enum SixFor2026HomePrompt {
    static let eyebrow = "Six for '26"
    static let actionTitle = "Thank someone now"
    static let dismissTitle = "Not today"

    static func isCalendarDay(_ ymd: String) -> Bool {
        let parts = ymd.split(separator: "-")
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              Int(parts[0]) != nil,
              let month = Int(parts[1]), (1...12).contains(month),
              let day = Int(parts[2]), (1...31).contains(day)
        else { return false }
        return true
    }

    static func dayOfMonth(_ ymd: String) -> Int? {
        guard isCalendarDay(ymd) else { return nil }
        return Int(ymd.suffix(2))
    }

    /// December 1 is the first prompt. Later days cycle through the list so the
    /// person changes even before a public accept lands.
    static func seed(onYMD ymd: String, prompts: [SixFor2026PromptSeed]) -> SixFor2026PromptSeed? {
        let sorted = prompts
            .filter { $0.day > 0 && normalize($0.prompt) != nil }
            .sorted { $0.day < $1.day }
        guard !sorted.isEmpty else { return nil }
        guard let day = dayOfMonth(ymd) else { return sorted[0] }
        let index = (day - 1) % sorted.count
        return sorted[index]
    }

    static func content(seed: SixFor2026PromptSeed, counted: Int, total: Int) -> SixFor2026HomePromptContent? {
        guard let ask = normalize(seed.prompt) else { return nil }
        let person = normalize(seed.theme) ?? ask
        let detail = person.caseInsensitiveCompare(ask) == .orderedSame ? "" : ask
        let goal = max(total, 1)
        let done = min(max(counted, 0), goal)
        return SixFor2026HomePromptContent(
            eyebrow: eyebrow,
            person: person,
            detail: detail,
            progress: "\(done) of \(goal)",
            actionTitle: actionTitle,
            dismissTitle: dismissTitle,
            promptDay: seed.day
        )
    }

    private static func normalize(_ raw: String?) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

struct SixFor2026HomePromptMemory: Equatable, Sendable {
    var shownYMD: String?
    var dismissedYMD: String?
    var startedYMD: String?
}

/// One Home visit per Eastern day. A later launch the same day stays quiet.
enum SixFor2026HomePromptGate {
    static func mayBegin(
        todayYMD: String,
        qualified: Int,
        total: Int,
        alreadySentToday: Bool,
        memory: SixFor2026HomePromptMemory
    ) -> Bool {
        guard SixFor2026HomePrompt.isCalendarDay(todayYMD) else { return false }
        guard qualified < max(total, 1) else { return false }
        if alreadySentToday { return false }
        if memory.dismissedYMD == todayYMD { return false }
        if memory.startedYMD == todayYMD { return false }
        if memory.shownYMD == todayYMD { return false }
        return true
    }

    static func alreadySent(todayYMD: String, slotDays: [String]) -> Bool {
        slotDays.contains(todayYMD)
    }
}

enum SixFor2026HomePromptStore {
    static let shownKey = "six26.homePrompt.shownYMD.v1"
    static let dismissedKey = "six26.homePrompt.dismissedYMD.v1"
    static let startedKey = "six26.homePrompt.startedYMD.v1"

    static func load(from defaults: UserDefaults = .standard) -> SixFor2026HomePromptMemory {
        SixFor2026HomePromptMemory(
            shownYMD: ymd(defaults.string(forKey: shownKey)),
            dismissedYMD: ymd(defaults.string(forKey: dismissedKey)),
            startedYMD: ymd(defaults.string(forKey: startedKey))
        )
    }

    static func markShown(_ ymd: String, in defaults: UserDefaults = .standard) {
        write(ymd, key: shownKey, defaults: defaults)
    }

    static func markDismissed(_ ymd: String, in defaults: UserDefaults = .standard) {
        write(ymd, key: dismissedKey, defaults: defaults)
    }

    static func markStarted(_ ymd: String, in defaults: UserDefaults = .standard) {
        write(ymd, key: startedKey, defaults: defaults)
    }

    private static func write(_ ymd: String, key: String, defaults: UserDefaults) {
        guard SixFor2026HomePrompt.isCalendarDay(ymd) else { return }
        defaults.set(ymd, forKey: key)
    }

    private static func ymd(_ raw: String?) -> String? {
        guard let raw, SixFor2026HomePrompt.isCalendarDay(raw) else { return nil }
        return raw
    }
}

/// Ordinary Home ask that replaces the Six for '26 prompt after the challenge.
///
/// Starts on 2027-01-01 in America/New_York. Tapping it opens a blank composer
/// with no campaign hint, prize, or challenge copy.
struct Start2027ThankYouPromptContent: Equatable, Sendable {
    var ask: String
    var actionTitle: String
    var dismissTitle: String

    var accessibilityLabel: String {
        [ask, actionTitle].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

enum Start2027ThankYouPrompt {
    static let firstDayYMD = "2027-01-01"
    static let timeZoneID = "America/New_York"
    static let ask = "Start 2027 with a thank-you"
    static let actionTitle = "Thank someone"
    static let dismissTitle = "Not today"
    static let analyticsSource = "start_2027_thank_you"

    static var content: Start2027ThankYouPromptContent {
        Start2027ThankYouPromptContent(
            ask: ask,
            actionTitle: actionTitle,
            dismissTitle: dismissTitle
        )
    }

    /// True from the first Eastern calendar day of 2027 onward.
    static func isActive(todayYMD: String) -> Bool {
        guard SixFor2026HomePrompt.isCalendarDay(todayYMD) else { return false }
        return todayYMD >= firstDayYMD
    }

    static func isActive(date: Date, timeZone: TimeZone) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let ymd = String(
            format: "%04d-%02d-%02d",
            parts.year ?? 0,
            parts.month ?? 0,
            parts.day ?? 0
        )
        return isActive(todayYMD: ymd)
    }
}

/// One Home visit per Eastern day, same quieting as the December ask.
enum Start2027ThankYouPromptGate {
    static func mayBegin(
        todayYMD: String,
        memory: SixFor2026HomePromptMemory
    ) -> Bool {
        guard Start2027ThankYouPrompt.isActive(todayYMD: todayYMD) else { return false }
        if memory.dismissedYMD == todayYMD { return false }
        if memory.startedYMD == todayYMD { return false }
        if memory.shownYMD == todayYMD { return false }
        return true
    }
}

enum Start2027ThankYouPromptStore {
    static let shownKey = "start2027.homePrompt.shownYMD.v1"
    static let dismissedKey = "start2027.homePrompt.dismissedYMD.v1"
    static let startedKey = "start2027.homePrompt.startedYMD.v1"

    static func load(from defaults: UserDefaults = .standard) -> SixFor2026HomePromptMemory {
        SixFor2026HomePromptMemory(
            shownYMD: ymd(defaults.string(forKey: shownKey)),
            dismissedYMD: ymd(defaults.string(forKey: dismissedKey)),
            startedYMD: ymd(defaults.string(forKey: startedKey))
        )
    }

    static func markShown(_ ymd: String, in defaults: UserDefaults = .standard) {
        write(ymd, key: shownKey, defaults: defaults)
    }

    static func markDismissed(_ ymd: String, in defaults: UserDefaults = .standard) {
        write(ymd, key: dismissedKey, defaults: defaults)
    }

    static func markStarted(_ ymd: String, in defaults: UserDefaults = .standard) {
        write(ymd, key: startedKey, defaults: defaults)
    }

    private static func write(_ ymd: String, key: String, defaults: UserDefaults) {
        guard SixFor2026HomePrompt.isCalendarDay(ymd) else { return }
        defaults.set(ymd, forKey: key)
    }

    private static func ymd(_ raw: String?) -> String? {
        guard let raw, SixFor2026HomePrompt.isCalendarDay(raw) else { return nil }
        return raw
    }
}
