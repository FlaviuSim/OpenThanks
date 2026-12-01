import Foundation
import UIKit
import UserNotifications
import Supabase

enum NotificationService {
    private static let fridayReminderId = "friday-gratitude-reminder"

    /// Local Gratitude Friday reminder — tap opens compose.
    static let fridayReminderTypeKey = "type"
    static let fridayReminderTypeValue = "gratitude_friday"
    /// UNIX timestamp for the Friday the prompt belongs to (used for starter copy).
    static let fridayPromptDateKey = "friday_prompt_date"
    /// Set when the Friday reminder is using that day's campaign prompt.
    static let campaignIdKey = "campaign_id"
    static let campaignDayKey = "campaign_day"
    static let campaignPromptKey = "campaign_prompt"

    struct CampaignNotificationContext {
        var id: String
        var day: Int
        var prompt: String
    }

    /// Local notification payload for a campaign prompt. Prompt text stays on device.
    static func campaignContext(from info: [AnyHashable: Any]) -> CampaignNotificationContext? {
        guard let id = info[campaignIdKey] as? String else { return nil }
        let trimmedId = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty else { return nil }
        let prompt = (info[campaignPromptKey] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !prompt.isEmpty else { return nil }
        let day: Int
        if let value = info[campaignDayKey] as? Int {
            day = value
        } else if let value = info[campaignDayKey] as? NSNumber {
            day = value.intValue
        } else {
            return nil
        }
        return CampaignNotificationContext(id: trimmedId, day: day, prompt: prompt)
    }

    struct DevicePushToken: Encodable {
        let userId: UUID
        let token: String
        let platform: String
        let environment: String

        enum CodingKeys: String, CodingKey {
            case userId = "user_id"
            case token
            case platform
            case environment
        }
    }

    static func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// Already granted (including provisional / ephemeral).
    static func isAuthorized() async -> Bool {
        isEnabledStatus(await authorizationStatus())
    }

    static func isEnabledStatus(_ status: UNAuthorizationStatus) -> Bool {
        switch status {
        case .authorized, .provisional, .ephemeral: true
        default: false
        }
    }

    static func authorizationStatusLabel(_ status: UNAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: "not_determined"
        case .denied: "denied"
        case .authorized: "authorized"
        case .provisional: "provisional"
        case .ephemeral: "ephemeral"
        @unknown default: "unknown"
        }
    }

    /// System has already answered — no custom prompt needed.
    static func hasResolvedAuthorization() async -> Bool {
        await authorizationStatus() != .notDetermined
    }

    /// - Parameter analyticsSource: `onboarding` / `settings` / `nudge` (PostHog).
    static func requestAuthorizationAndRegisterForPushes(
        analyticsSource: String = "settings"
    ) async -> Bool {
        do {
            let status = await authorizationStatus()
            let promptedSystem = status == .notDetermined
            let granted: Bool
            if promptedSystem {
                Analytics.pushPermissionPrompted(source: analyticsSource, prePrompt: false)
                granted = try await UNUserNotificationCenter.current()
                    .requestAuthorization(options: [.alert, .badge, .sound])
                let newStatus = await authorizationStatus()
                if granted {
                    Analytics.pushPermissionGranted(
                        source: analyticsSource,
                        authorizationStatus: authorizationStatusLabel(newStatus)
                    )
                } else {
                    Analytics.pushPermissionDenied(source: analyticsSource)
                }
            } else {
                granted = isEnabledStatus(status)
            }
            await Analytics.syncPermissionPersonProperties()
            guard granted else { return false }
            WatchComposeNotification.registerCategories()
            await MainActor.run {
                UIApplication.shared.registerForRemoteNotifications()
            }
            return true
        } catch {
            await Analytics.syncPermissionPersonProperties()
            return false
        }
    }

    /// Marks content so Watch (and iPhone) can route the tap into compose / record.
    private static func applyComposeCategory(_ content: UNMutableNotificationContent) {
        content.categoryIdentifier = WatchComposeNotification.categoryIdentifier
    }

    /// Why enabling a Settings notification toggle failed (nil = success).
    enum ReminderEnableFailure: Equatable {
        case notificationsDenied
        case calendarDenied
        case schedulingFailed
    }

    static func enableFridayReminder(
        analyticsSource: String = "settings"
    ) async -> ReminderEnableFailure? {
        guard await requestAuthorizationAndRegisterForPushes(analyticsSource: analyticsSource) else {
            return .notificationsDenied
        }

        await disableFridayReminder()

        let fireDate = FridayPrompts.nextFridayNineAM()
        let prompt = FridayPrompts.prompt(for: fireDate)
        let campaign = CampaignFeedCache.shared.prompt(on: fireDate)

        let content = UNMutableNotificationContent()
        if let campaign {
            content.title = "\(CampaignFeed.cardTitle) · Day \(campaign.day)"
            content.body = clippedNotification(campaign.prompt, limit: 180)
        } else {
            content.title = "\(prompt.emoji) \(prompt.headline)"
            content.body = prompt.body
        }
        content.sound = .default
        applyComposeCategory(content)
        var info: [String: Any] = [
            fridayReminderTypeKey: fridayReminderTypeValue,
            fridayPromptDateKey: fireDate.timeIntervalSince1970,
        ]
        if let campaign, let feedId = CampaignFeedCache.shared.current()?.id {
            info[campaignIdKey] = feedId
            info[campaignDayKey] = campaign.day
            info[campaignPromptKey] = campaign.prompt
        }
        content.userInfo = info

        let components = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute],
            from: fireDate
        )
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let request = UNNotificationRequest(
            identifier: fridayReminderId,
            content: content,
            trigger: trigger
        )

        do {
            try await UNUserNotificationCenter.current().add(request)
            return nil
        } catch {
            return .schedulingFailed
        }
    }

    /// Re-schedules only if the toggle is on and permission is granted.
    static func refreshFridayReminderIfEnabled(_ enabled: Bool) async {
        guard enabled else {
            await disableFridayReminder()
            return
        }
        guard await isAuthorized() else { return }
        _ = await enableFridayReminder()
    }

    static func disableFridayReminder() async {
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: [fridayReminderId])
    }

    // MARK: Post-accept “Remind me tonight”

    private static let postAcceptRemindId = "post-accept-remind"
    static let postAcceptRemindTypeValue = "post_accept_remind"
    static let postAcceptRemindMessageKey = "messageDraft"
    static let postAcceptRemindParentIdKey = "inspiredByGratitudeId"
    static let postAcceptRemindParentNameKey = "inspiredByAuthorName"

    /// Fire tonight at 8pm local when that’s still ≥45 minutes away; otherwise ~2 hours from now.
    static func postAcceptRemindFireDate(
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Date {
        var cal = calendar
        cal.timeZone = .current
        if let eight = cal.date(bySettingHour: 20, minute: 0, second: 0, of: now),
           eight.timeIntervalSince(now) >= 45 * 60 {
            return eight
        }
        return now.addingTimeInterval(2 * 60 * 60)
    }

    /// One-shot local reminder after accepting — opens compose with a starter draft.
    /// Returns false when notification permission is denied.
    @discardableResult
    static func schedulePostAcceptRemind(
        messageDraft: String,
        inspiredByGratitudeId: UUID?,
        inspiredByAuthorName: String?,
        analyticsSource: String = "post_accept_remind"
    ) async -> Bool {
        guard await requestAuthorizationAndRegisterForPushes(analyticsSource: analyticsSource) else {
            return false
        }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [postAcceptRemindId])

        let fire = postAcceptRemindFireDate()
        guard let trigger = localCalendarTrigger(at: fire) else {
            // Fall back to a time-interval trigger if the calendar trigger is rejected.
            let delay = max(fire.timeIntervalSinceNow, 60)
            let content = postAcceptRemindContent(
                messageDraft: messageDraft,
                inspiredByGratitudeId: inspiredByGratitudeId,
                inspiredByAuthorName: inspiredByAuthorName
            )
            let request = UNNotificationRequest(
                identifier: postAcceptRemindId,
                content: content,
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
            )
            do {
                try await center.add(request)
                Analytics.capture("post_accept_remind_scheduled", [
                    "fire_mode": "interval",
                    "delay_seconds": Int(delay),
                ])
                return true
            } catch {
                return false
            }
        }

        let content = postAcceptRemindContent(
            messageDraft: messageDraft,
            inspiredByGratitudeId: inspiredByGratitudeId,
            inspiredByAuthorName: inspiredByAuthorName
        )
        let request = UNNotificationRequest(
            identifier: postAcceptRemindId,
            content: content,
            trigger: trigger
        )
        do {
            try await center.add(request)
            Analytics.capture("post_accept_remind_scheduled", [
                "fire_mode": "calendar",
            ])
            return true
        } catch {
            return false
        }
    }

    private static func postAcceptRemindContent(
        messageDraft: String,
        inspiredByGratitudeId: UUID?,
        inspiredByAuthorName: String?
    ) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "Pass the warmth on?"
        content.body = "A short thank-you is enough — don’t worry about the wording."
        content.sound = .default
        applyComposeCategory(content)
        var info: [String: Any] = [
            fridayReminderTypeKey: postAcceptRemindTypeValue,
            postAcceptRemindMessageKey: messageDraft,
        ]
        if let inspiredByGratitudeId {
            info[postAcceptRemindParentIdKey] = inspiredByGratitudeId.uuidString
        }
        if let name = inspiredByAuthorName?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty {
            info[postAcceptRemindParentNameKey] = name
        }
        content.userInfo = info
        return content
    }

    // MARK: Calendar evening gratitude nudge

    private static let calendarNudgeId = "calendar-gratitude-nudge"
    static let calendarNudgeTypeValue = "calendar_gratitude_nudge"
    static let calendarNudgeNameKey = "recipientName"
    static let calendarNudgeEmailKey = "recipientEmail"
    static let calendarNudgeMessageKey = "messageDraft"
    static let calendarNudgeMeetingKey = "meetingTitle"
    static let calendarNudgeEventIdKey = "eventId"

    /// 8:00 PM local on `day`.
    static func calendarNudgeFireDate(on day: Date = Date(), calendar: Calendar = .current) -> Date? {
        var cal = calendar
        cal.timeZone = .current
        return cal.date(bySettingHour: 20, minute: 0, second: 0, of: day)
    }

    /// Calendar trigger for an exact local minute. Nil when the next fire would
    /// be early — a past `UNCalendarNotificationTrigger` is delivered immediately.
    static func localCalendarTrigger(at fireDate: Date, calendar: Calendar = .current) -> UNCalendarNotificationTrigger? {
        var cal = calendar
        cal.timeZone = .current
        var components = DateComponents()
        components.calendar = cal
        components.timeZone = cal.timeZone
        components.year = cal.component(.year, from: fireDate)
        components.month = cal.component(.month, from: fireDate)
        components.day = cal.component(.day, from: fireDate)
        components.hour = cal.component(.hour, from: fireDate)
        components.minute = cal.component(.minute, from: fireDate)
        components.second = 0
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        guard let next = trigger.nextTriggerDate(),
              next >= fireDate.addingTimeInterval(-90)
        else { return nil }
        return trigger
    }

    /// Weekday 8:00 PM local — only when today’s calendar yields a strong candidate.
    static func refreshCalendarGratitudeNudgeIfEnabled(
        _ enabled: Bool,
        authorId: UUID? = nil,
        selfEmails: Set<String> = [],
        selfFullName: String? = nil
    ) async {
        guard enabled else {
            await disableCalendarGratitudeNudge()
            return
        }
        guard await isAuthorized() else {
            await disableCalendarGratitudeNudge()
            return
        }
        guard CalendarMeetingAggregator.hasAnyConnectedSource else {
            await disableCalendarGratitudeNudge()
            return
        }

        let cal = Calendar.current
        let now = Date()
        let weekday = cal.component(.weekday, from: now)
        if weekday == 1 || weekday == 7 {
            await disableCalendarGratitudeNudge()
            return
        }

        guard let eightPM = calendarNudgeFireDate(on: now, calendar: cal) else {
            await disableCalendarGratitudeNudge()
            return
        }

        let resolvedAuthorId = await resolveAuthorId(authorId)

        // Past tonight’s window — keep a delivered banner, and put the row in
        // Notifications at 8:00 PM rather than at whatever time the app next opens.
        if now >= eightPM {
            if !CalendarThankSuggestionStore.containsSuggestion(on: now),
               let nudge = await CalendarThankSuggestionService.resolveNudge(
                   for: now,
                   authorId: resolvedAuthorId,
                   selfEmails: selfEmails,
                   selfFullName: selfFullName,
                   now: now
               ) {
                CalendarThankSuggestionStore.upsert(from: nudge, at: eightPM)
            }
            if now >= eightPM.addingTimeInterval(3 * 60) {
                await disableCalendarGratitudeNudge()
            }
            return
        }

        // Anything shown before 8:00 PM is the early alert. Drop it and reschedule.
        await clearUnsentCalendarNudge()

        guard let nudge = await CalendarThankSuggestionService.resolveNudge(
            for: now,
            authorId: resolvedAuthorId,
            selfEmails: selfEmails,
            selfFullName: selfFullName,
            now: now
        ) else {
            return
        }

        guard let trigger = localCalendarTrigger(at: eightPM, calendar: cal) else {
            return
        }

        let content = calendarNudgeContent(for: nudge)
        let request = UNNotificationRequest(
            identifier: calendarNudgeId,
            content: content,
            trigger: trigger
        )

        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            // Leave unscheduled if the system rejects the request.
        }
    }

    /// Writes the in-app row when the 8:00 PM banner is actually delivered.
    static func recordDeliveredCalendarNudge(
        userInfo: [AnyHashable: Any],
        at date: Date = Date()
    ) {
        let name = (userInfo[calendarNudgeNameKey] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !name.isEmpty else { return }
        let meeting = (userInfo[calendarNudgeMeetingKey] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let email = (userInfo[calendarNudgeEmailKey] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = userInfo[calendarNudgeMessageKey] as? String
        let eventId = (userInfo[calendarNudgeEventIdKey] as? String) ?? calendarNudgeId
        let nudge = GratitudeNudge(
            personName: name,
            email: (email?.isEmpty == false) ? email : nil,
            meetingTitle: meeting.isEmpty ? "Meeting" : meeting,
            reason: "",
            eventId: eventId,
            day: Calendar.current.startOfDay(for: date),
            score: 0,
            messageDraft: draft
        )
        CalendarThankSuggestionStore.upsert(from: nudge, at: date)
    }

    private static func resolveAuthorId(_ authorId: UUID?) async -> UUID? {
        if let authorId { return authorId }
        if let session = try? await supabase.auth.session {
            return session.user.id
        }
        return nil
    }

    /// Removes a not-yet-due nudge from Notification Center and the in-app list.
    private static func clearUnsentCalendarNudge() async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [calendarNudgeId])
        center.removeDeliveredNotifications(withIdentifiers: [calendarNudgeId])
        CalendarThankSuggestionStore.remove(on: Date())
    }

    /// Builds the same notification content used for the evening nudge.
    private static func calendarNudgeContent(for nudge: GratitudeNudge) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "🤝 Someone to thank tonight?"
        let reason = nudge.reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if !reason.isEmpty, reason.count <= 120 {
            content.body = "Thank \(nudge.personName)? \(reason)"
        } else {
            let meetingBit = nudge.meetingTitle.count <= 40
                ? " about \(nudge.meetingTitle)"
                : ""
            content.body = "You met with \(nudge.personName)\(meetingBit) — send a quick thanks?"
        }
        if let campaign = CampaignFeedCache.shared.prompt(on: Date()) {
            content.subtitle = "Day \(campaign.day) · \(clippedNotification(campaign.prompt, limit: 80))"
        }
        content.sound = .default
        applyComposeCategory(content)

        var info: [String: Any] = [
            fridayReminderTypeKey: calendarNudgeTypeValue,
            calendarNudgeNameKey: nudge.personName,
            calendarNudgeMeetingKey: nudge.meetingTitle,
            calendarNudgeEventIdKey: nudge.eventId,
        ]
        if let email = nudge.email {
            info[calendarNudgeEmailKey] = email
        }
        if let draft = nudge.messageDraft {
            info[calendarNudgeMessageKey] = draft
        }
        content.userInfo = info
        return content
    }

    private static func clippedNotification(_ text: String, limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit, limit > 1 else { return trimmed }
        let end = trimmed.index(trimmed.startIndex, offsetBy: limit - 1)
        return String(trimmed[..<end]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    /// Fires a one-shot test notification in a few seconds with tonight’s resolved candidate.
    /// Used by the founder / DEBUG troubleshoot panel — does not change the 8pm schedule.
    /// - Returns: the nudge on success, or a user-facing error string.
    static func scheduleTestCalendarNudge(
        authorId: UUID?,
        selfEmails: Set<String> = [],
        selfFullName: String? = nil,
        delaySeconds: TimeInterval = 3
    ) async -> (nudge: GratitudeNudge?, error: String?) {
        guard await isAuthorized() else {
            return (nil, "Notifications are off for OpenThanks.")
        }
        let resolvedAuthorId = await resolveAuthorId(authorId)
        guard let nudge = await CalendarThankSuggestionService.resolveNudge(
            for: Date(),
            authorId: resolvedAuthorId,
            selfEmails: selfEmails,
            selfFullName: selfFullName,
            now: Date()
        ) else {
            return (nil, "No calendar candidate right now (empty history, still backfilling, or no strong match).")
        }

        let content = calendarNudgeContent(for: nudge)
        content.title = "🧪 Test · \(content.title)"
        let delay = max(delaySeconds, 1)
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
        let request = UNNotificationRequest(
            identifier: "\(calendarNudgeId)-test",
            content: content,
            trigger: trigger
        )
        do {
            try await UNUserNotificationCenter.current().add(request)
            return (nudge, nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    /// Enables the evening nudge: notification permission + any calendar source, then schedule.
    /// Returns nil on success. Preference can stay on even when there’s no candidate tonight.
    /// - Parameter requestAppleIfNeeded: When true and no source is connected, prompts EventKit.
    static func enableCalendarGratitudeNudge(
        authorId: UUID?,
        selfEmails: Set<String>,
        selfFullName: String? = nil,
        requestAppleIfNeeded: Bool = true,
        analyticsSource: String = "settings"
    ) async -> ReminderEnableFailure? {
        guard await requestAuthorizationAndRegisterForPushes(analyticsSource: analyticsSource) else {
            return .notificationsDenied
        }

        if !CalendarMeetingAggregator.hasAnyConnectedSource {
            guard requestAppleIfNeeded else {
                return .calendarDenied
            }
            switch CalendarMeetingService.accessState {
            case .fullAccess:
                break
            case .notDetermined:
                guard await CalendarMeetingService.requestAccess(analyticsSource: analyticsSource) else {
                    return .calendarDenied
                }
            case .denied, .restricted, .writeOnly:
                return .calendarDenied
            }
        }

        guard CalendarMeetingAggregator.hasAnyConnectedSource else {
            return .calendarDenied
        }

        await refreshCalendarGratitudeNudgeIfEnabled(
            true,
            authorId: authorId,
            selfEmails: selfEmails,
            selfFullName: selfFullName
        )
        return nil
    }

    static func disableCalendarGratitudeNudge() async {
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: [calendarNudgeId])
    }

    /// Local reminder from Siri — tapping it opens compose for that person.
    static let thankReminderTypeKey = "type"
    static let thankReminderTypeValue = "thank_reminder"
    static let thankReminderNameKey = "recipientName"

    static func scheduleThankReminder(recipientName: String, fireDate: Date) async throws {
        let content = UNMutableNotificationContent()
        content.title = "Time to say thanks"
        content.body = "Thank \(recipientName) on OpenThanks"
        content.sound = .default
        applyComposeCategory(content)
        content.userInfo = [
            thankReminderTypeKey: thankReminderTypeValue,
            thankReminderNameKey: recipientName,
        ]

        let interval = max(fireDate.timeIntervalSinceNow, 45)
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        let id = "thank-reminder-\(UUID().uuidString)"
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        try await UNUserNotificationCenter.current().add(request)
    }

    /// Local wake so we can start the streak Live Activity on the grace day.
    private static let streakLiveActivityWakeId = "streak-live-activity-wake"
    static let streakLiveActivityWakeTypeValue = "streak_live_activity_wake"

    /// Fires at 8:00 AM local on `day` (start-of-day input). Starts Live Activity on open/tap.
    static func scheduleStreakLiveActivityWake(on day: Date) async {
        await cancelStreakLiveActivityWake()

        let cal = Calendar.current
        let start = cal.startOfDay(for: day)
        guard let fireDate = cal.date(bySettingHour: 8, minute: 0, second: 0, of: start) else { return }

        // If 8am already passed on that day, fire a minute from now (still same grace day).
        let effectiveFire: Date
        if fireDate <= Date() {
            guard cal.isDateInToday(start) else { return }
            effectiveFire = Date().addingTimeInterval(60)
        } else {
            effectiveFire = fireDate
        }

        guard await isAuthorized() else { return }

        let content = UNMutableNotificationContent()
        content.title = "Keep your streak going"
        content.body = "You have today to share a thanks before midnight."
        content.sound = .default
        applyComposeCategory(content)
        content.userInfo = [
            thankReminderTypeKey: streakLiveActivityWakeTypeValue,
        ]

        let components = cal.dateComponents(
            [.year, .month, .day, .hour, .minute],
            from: effectiveFire
        )
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let request = UNNotificationRequest(
            identifier: streakLiveActivityWakeId,
            content: content,
            trigger: trigger
        )
        try? await UNUserNotificationCenter.current().add(request)
    }

    static func cancelStreakLiveActivityWake() async {
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: [streakLiveActivityWakeId])
        UNUserNotificationCenter.current()
            .removeDeliveredNotifications(withIdentifiers: [streakLiveActivityWakeId])
    }

    static func uploadDeviceToken(_ token: String, userId: UUID) async {
        // DEBUG → APNs sandbox; Release / TestFlight / App Store → production.
        #if DEBUG
        let environment = "sandbox"
        #else
        let environment = "production"
        #endif
        // Prefer RPC so a token previously tied to another account on this device
        // can be reclaimed (plain upsert hits RLS UPDATE USING without the claim policy).
        struct RPCParams: Encodable {
            let p_token: String
            let p_platform: String
            let p_environment: String
        }
        let row = DevicePushToken(
            userId: userId,
            token: token,
            platform: "ios",
            environment: environment
        )
        do {
            try await supabase.rpc(
                "upsert_device_push_token",
                params: RPCParams(
                    p_token: token,
                    p_platform: "ios",
                    p_environment: environment
                )
            ).execute()
            Analytics.pushTokenRegistered()
            return
        } catch {
            // Fall through — migration may not be applied yet.
        }

        do {
            // Drop our prior rows for this token (RLS allows own deletes), then upsert.
            _ = try? await supabase.from("device_push_tokens")
                .delete()
                .eq("token", value: token)
                .eq("user_id", value: userId.uuidString.lowercased())
                .execute()
            try await supabase.from("device_push_tokens")
                .upsert(row, onConflict: "token", returning: .minimal)
                .execute()
            Analytics.pushTokenRegistered()
        } catch {
            print(
                "Couldn't save push token: \(error.localizedDescription). "
                    + "Apply supabase/migrations/20261126_upsert_device_push_token.sql on Supabase."
            )
        }
    }
}
