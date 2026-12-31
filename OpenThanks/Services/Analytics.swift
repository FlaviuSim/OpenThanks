import Foundation
import PostHog

/// Thin wrapper around PostHog so call sites stay simple and consistent with the web app.
///
/// **App Store / privacy posture**
/// - First-party product analytics only (improve OpenThanks — not ads or cross-app tracking).
/// - `PrivacyInfo.xcprivacy` declares `NSPrivacyTracking = false` — no ATT prompt.
/// - `personProfiles = .identifiedOnly` — no anonymous person profiles.
/// - Internal / simulator traffic is excluded (see below).
///
/// Exclusion (no product events):
/// - iOS Simulator (unless DEBUG “Send Analytics” is on)
/// - DEBUG builds (unless that toggle is on)
/// - Known internal emails are tagged `is_internal: true` — filter them out
///   in PostHog insights. We do **not** SDK-`optOut()` founders: that was
///   persisted across launches and blocked later `identify` calls, so iOS
///   installs never got a person profile for those UUIDs.
enum Analytics {
    private static let forceEnableKey = "ot_analytics_force_enable"

    /// Keep in sync with web `lib/analytics-internal.ts`.
    static let internalEmails: Set<String> = [
        "flaviu@simihaian.com",
        "flsimihaian@gmail.com",
    ]

    private static var didSetup = false
    private static let iso8601 = ISO8601DateFormatter()

    /// Marketing version. Read from the bundle; no disk or network I/O.
    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// `appreciation_accepted.pay_it_forward_skip_reason` when the note was
    /// already accepted and this screen has no host that presents the card.
    static let payItForwardSkipAlreadyResolved = "already_resolved"

    private static var forceEnabled: Bool {
        UserDefaults.standard.bool(forKey: forceEnableKey)
    }

    /// Simulator and DEBUG never capture unless the Settings toggle is on.
    private static var shouldSkipCapture: Bool {
        #if targetEnvironment(simulator)
        return !forceEnabled
        #elseif DEBUG
        return !forceEnabled
        #else
        return false
        #endif
    }

    static func isInternalEmail(_ email: String?) -> Bool {
        guard let email = email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !email.isEmpty else { return false }
        return internalEmails.contains(email)
    }

    static func setup() {
        guard !shouldSkipCapture else { return }
        guard !didSetup else { return }
        guard !AppConfig.postHogKey.isEmpty else { return }

        let config = PostHogConfig(
            projectToken: AppConfig.postHogKey,
            host: AppConfig.postHogHost
        )
        // First-party funnel metrics — declared in PrivacyInfo.xcprivacy (not tracking).
        config.captureScreenViews = true
        config.captureApplicationLifecycleEvents = true
        config.personProfiles = .identifiedOnly
        PostHogSDK.shared.setup(config)
        // Clear stale founder opt-out from older app builds so identify can run.
        PostHogSDK.shared.optIn()
        didSetup = true
        capture("app_opened", ["platform": "ios"])
        Task { await syncPermissionPersonProperties() }
    }

    /// DEBUG Settings: allow sending from Simulator / Debug builds.
    static func setForceEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: forceEnableKey)
        if enabled {
            setup()
            PostHogSDK.shared.optIn()
        } else if didSetup {
            PostHogSDK.shared.optOut()
        }
    }

    static func identify(userId: UUID, email: String? = nil, name: String? = nil) {
        guard !shouldSkipCapture else { return }
        guard didSetup else { return }
        // Identify must always be allowed — even for founders — or PostHog
        // never creates a person for the UUID / never merges Application Installed.
        PostHogSDK.shared.optIn()

        var props: [String: Any] = ["platform": "ios"]
        if let email, !email.isEmpty { props["email"] = email }
        if let name, !name.isEmpty { props["name"] = name }
        let isInternal = isInternalEmail(email)
        props["is_internal"] = isInternal
        let distinctId = userId.uuidString.lowercased()
        PostHogSDK.shared.identify(distinctId, userProperties: props)
        // Flush promptly so `$identify` lands even if the app is backgrounded.
        PostHogSDK.shared.flush()
        Task { await syncPermissionPersonProperties() }
    }

    static func reset() {
        guard !shouldSkipCapture else { return }
        guard didSetup else { return }
        PostHogSDK.shared.reset()
        PostHogSDK.shared.optIn()
    }

    static func capture(_ event: String, _ properties: [String: Any] = [:]) {
        capture(
            event,
            properties,
            userProperties: nil,
            userPropertiesSetOnce: nil
        )
    }

    static func capture(
        _ event: String,
        _ properties: [String: Any] = [:],
        userProperties: [String: Any]?,
        userPropertiesSetOnce: [String: Any]?
    ) {
        guard !shouldSkipCapture else { return }
        guard didSetup else { return }
        var props = properties
        props["platform"] = props["platform"] ?? "ios"
        PostHogSDK.shared.capture(
            event,
            properties: props,
            userProperties: userProperties,
            userPropertiesSetOnce: userPropertiesSetOnce
        )
    }

    static func setPersonProperties(
        _ set: [String: Any],
        setOnce: [String: Any] = [:]
    ) {
        guard !shouldSkipCapture else { return }
        guard didSetup else { return }
        PostHogSDK.shared.setPersonProperties(
            userPropertiesToSet: set.isEmpty ? nil : set,
            userPropertiesToSetOnce: setOnce.isEmpty ? nil : setOnce
        )
    }

    // MARK: - Push / calendar permission state

    /// Re-reads system notification + calendar linkage and `$set`s person properties.
    /// Safe to call on every launch / foreground — catches flips made in iOS Settings.
    static func syncPermissionPersonProperties() async {
        guard !shouldSkipCapture else { return }
        guard didSetup else { return }

        let status = await NotificationService.authorizationStatus()
        let pushEnabled = NotificationService.isEnabledStatus(status)
        let statusLabel = NotificationService.authorizationStatusLabel(status)

        let appleLinked = CalendarMeetingService.hasFullAccess
        let googleLinked = GoogleCalendarService.isConnected
        let calendarLinked = appleLinked || googleLinked
        let provider = calendarProviderLabel(apple: appleLinked, google: googleLinked)
        let accessLevel = calendarAccessLevelLabel()

        var set: [String: Any] = [
            "push_enabled": pushEnabled,
            "push_authorization_status": statusLabel,
            "calendar_linked": calendarLinked,
        ]
        if let provider {
            set["calendar_provider"] = provider
        } else {
            set["calendar_provider"] = ""
        }
        if let accessLevel {
            set["calendar_access_level"] = accessLevel
        }

        var setOnce: [String: Any] = [:]
        let now = iso8601.string(from: Date())
        if pushEnabled {
            setOnce["first_push_enabled_at"] = now
        }
        if calendarLinked {
            setOnce["first_calendar_linked_at"] = now
        }

        setPersonProperties(set, setOnce: setOnce)
    }

    static func pushPermissionPrompted(source: String, prePrompt: Bool) {
        capture("push_permission_prompted", [
            "source": source,
            "pre_prompt": prePrompt,
        ])
    }

    static func pushPermissionGranted(source: String, authorizationStatus: String) {
        let now = iso8601.string(from: Date())
        capture(
            "push_permission_granted",
            [
                "source": source,
                "authorization_status": authorizationStatus,
            ],
            userProperties: [
                "push_enabled": true,
                "push_authorization_status": authorizationStatus,
            ],
            userPropertiesSetOnce: ["first_push_enabled_at": now]
        )
    }

    static func pushPermissionDenied(source: String) {
        capture(
            "push_permission_denied",
            ["source": source],
            userProperties: [
                "push_enabled": false,
                "push_authorization_status": "denied",
            ],
            userPropertiesSetOnce: nil
        )
    }

    /// APNs registration succeeded — never include the token value.
    static func pushTokenRegistered() {
        capture("push_token_registered")
    }

    static func calendarPermissionPrompted(source: String) {
        capture("calendar_permission_prompted", calendarPromptProps(source: source))
    }

    /// `post_first_send` is true once this device knows a thank-you was sent.
    /// Automatic prompts only happen in that case; Settings can still ask before.
    private static func calendarPromptProps(source: String) -> [String: Any] {
        [
            "source": source,
            "post_first_send": FirstThanksSent.hasSent(),
        ]
    }

    /// User dismissed the calendar connect UI without linking (onboarding / Home banner / settings).
    static func calendarPermissionSkipped(source: String) {
        capture(
            "calendar_permission_skipped",
            calendarPromptProps(source: source),
            userProperties: [
                "calendar_linked": false,
            ],
            userPropertiesSetOnce: nil
        )
        Task { await syncPermissionPersonProperties() }
    }

    static func calendarConnected(
        provider: String,
        accessLevel: String,
        source: String
    ) {
        let now = iso8601.string(from: Date())
        capture(
            "calendar_connected",
            [
                "provider": provider,
                "access_level": accessLevel,
                "source": source,
                "post_first_send": FirstThanksSent.hasSent(),
            ],
            userProperties: [
                "calendar_linked": true,
                "calendar_provider": provider,
                "calendar_access_level": accessLevel,
            ],
            userPropertiesSetOnce: ["first_calendar_linked_at": now]
        )
        Task { await syncPermissionPersonProperties() }
    }

    static func calendarPermissionDenied(source: String) {
        capture("calendar_permission_denied", calendarPromptProps(source: source))
        Task { await syncPermissionPersonProperties() }
    }

    static func calendarServerConnected(provider: String) {
        capture(
            "calendar_server_connected",
            ["provider": provider],
            userProperties: ["calendar_server_sync": true],
            userPropertiesSetOnce: nil
        )
    }

    static func calendarBackfillComplete(provider: String) {
        capture("calendar_backfill_complete", ["provider": provider])
    }

    static func calendarAISuggested(source: String) {
        capture("calendar_ai_suggested", ["source": source])
    }

    static func calendarAIThankOpened() {
        capture("calendar_ai_thank_opened")
    }

    static func calendarAIThankSent() {
        capture("calendar_ai_thank_sent")
    }

    // MARK: - Home first thank-you

    /// Home became visible. `reason` is `appear`, `foreground`, `tab`, or `retap`.
    static func homeViewed(visitNumber: Int, reason: String) {
        capture(HomeScreenView.event, [
            "visit_number": visitNumber,
            "reason": reason,
        ])
    }

    static func firstThanksCardShown(visitNumber: Int, suggestionKind: String) {
        capture("first_thanks_card_shown", [
            "visit_number": visitNumber,
            "suggestion_kind": suggestionKind,
        ])
    }

    /// `target` is `person`, `relationship`, or `anyone`. `source` is `thanked_you`,
    /// `calendar`, `recent`, `relationship`, or `anyone`. No names.
    static func firstThanksCardTapped(
        visitNumber: Int,
        target: String,
        source: String,
        relationship: String?
    ) {
        var props: [String: Any] = [
            "visit_number": visitNumber,
            "target": target,
            "suggestion_source": source,
        ]
        if let relationship, !relationship.isEmpty {
            props["relationship"] = relationship
        }
        capture("first_thanks_card_tapped", props)
    }

    static func firstThanksCardDismissed(visitNumber: Int) {
        capture("first_thanks_card_dismissed", [
            "visit_number": visitNumber,
        ])
    }

    static func calendarDisconnected(provider: String) {
        // Recompute after disconnect so dual-provider users stay `calendar_linked`.
        let stillLinked = CalendarMeetingAggregator.hasAnyConnectedSource
        let providerLabel = calendarProviderLabel(
            apple: CalendarMeetingService.hasFullAccess,
            google: GoogleCalendarService.isConnected
        )
        var set: [String: Any] = [
            "calendar_linked": stillLinked,
            "calendar_provider": providerLabel ?? "",
        ]
        if let level = calendarAccessLevelLabel() {
            set["calendar_access_level"] = level
        } else {
            set["calendar_access_level"] = ""
        }
        capture(
            "calendar_disconnected",
            ["provider": provider],
            userProperties: set,
            userPropertiesSetOnce: nil
        )
        Task { await syncPermissionPersonProperties() }
    }

    private static func calendarProviderLabel(apple: Bool, google: Bool) -> String? {
        switch (apple, google) {
        case (true, true): return "apple_eventkit+google"
        case (true, false): return "apple_eventkit"
        case (false, true): return "google"
        case (false, false): return nil
        }
    }

    private static func calendarAccessLevelLabel() -> String? {
        if CalendarMeetingService.hasFullAccess { return "full" }
        if CalendarMeetingService.accessState == .writeOnly { return "write_only" }
        if GoogleCalendarService.isConnected { return "full" }
        return nil
    }

    // MARK: - Sign-in funnel
    //
    // Welcome page → Get Started (`prelogin_onboarding_completed`) →
    // sign-in screen → 18+ ticked → method tapped →
    // `auth_signed_in` (method) or `sign_in_failed` (method, error).
    // `capture` / `identify` only enqueue with PostHog. Callers must not await them.

    /// First screen (the one-page promise). Once per time that screen appears.
    static func welcomePageViewed() {
        capture("welcome_page_viewed")
    }

    /// Sign-in screen (Apple, Google, LinkedIn, email, phone, passkey).
    static func signInScreenViewed() {
        capture("sign_in_screen_viewed")
    }

    /// 18+ checkbox turned on. Unticking does not emit.
    static func signInAgeConfirmed() {
        capture("sign_in_age_confirmed")
    }

    /// A sign-in method button was tapped after the age gate. `method` is
    /// `apple`, `google`, `linkedin`, `passkey`, `email`, or `phone`.
    static func signInMethodTapped(_ method: String) {
        capture("sign_in_method_tapped", ["method": method])
    }

    /// Sign-in attempt failed. `error` is a short, redacted message — no
    /// address, phone number, code, or token.
    static func signInFailed(method: String, error: String) {
        let message = sanitizedAuthError(error)
        capture("sign_in_failed", [
            "method": method,
            "error": message.isEmpty ? "unknown" : message,
        ])
    }

    /// Successful sign-in (all methods). Includes `platform: ios` automatically.
    /// This is the funnel's sign-in succeeded event (`method`, plus `is_signup` when true).
    static func authSignedIn(method: String, isSignup: Bool = false) {
        var props: [String: Any] = ["method": method]
        if isSignup { props["is_signup"] = true }
        capture("auth_signed_in", props)
    }

    /// Strip contact details before a failed sign-in is queued.
    private static func sanitizedAuthError(_ error: String) -> String {
        var text = error.trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns = [
            (#"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#, "[email]"),
            (#"\+?\d[\d\s().-]{6,}\d"#, "[phone]"),
        ]
        for (pattern, replacement) in patterns {
            guard let regex = try? NSRegularExpression(
                pattern: pattern,
                options: [.caseInsensitive]
            ) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            text = regex.stringByReplacingMatches(
                in: text,
                range: range,
                withTemplate: replacement
            )
        }
        return String(text.prefix(200))
    }

    // MARK: - Campaign prompts

    private static var shownCampaignDays: Set<String> = []

    /// Once per campaign day per process. The prompt text is not a property.
    static func campaignPromptShown(campaign: String, day: Int) {
        let key = "\(campaign)|\(day)"
        guard shownCampaignDays.insert(key).inserted else { return }
        capture("campaign_prompt_shown", ["campaign": campaign, "day": day])
        if campaign == "six-for-2026" {
            capture("six26_prompt_shown", ["campaign": campaign, "day": day])
        }
    }

    static func campaignPromptTapped(campaign: String, day: Int) {
        capture(CampaignPromptCardModel.tapEvent, ["campaign": campaign, "day": day])
        if campaign == "six-for-2026" {
            capture("six26_prompt_tapped", ["campaign": campaign, "day": day])
        }
    }

    // MARK: - Compose funnel (aligned with web PostHog events)

    static func appreciationFormStarted(
        source: String,
        formSessionId: String? = nil,
        promptExperiment: String? = nil,
        promptVariant: String? = nil
    ) {
        // `source` / `entry_button` = which control opened compose (FAB, sidebar, nudge, …).
        var props: [String: Any] = [
            "source": source,
            "entry_button": source,
        ]
        mergePromptExperiment(&props, experiment: promptExperiment, variant: promptVariant)
        capture("appreciation_form_started", formProps(props, formSessionId: formSessionId))
    }

    /// Compose chrome taps (emoji tray, mic, link, photo, AI, visibility, save, …).
    /// `button` is a stable label; optional `detail` is emoji glyph / AI style / placement.
    static func appreciationComposeButtonTapped(
        button: String,
        source: String? = nil,
        formSessionId: String? = nil,
        detail: String? = nil
    ) {
        var props: [String: Any] = [
            "button": button,
            "button_label": button,
            "surface": "compose",
        ]
        if let source { props["source"] = source }
        if let detail, !detail.isEmpty { props["detail"] = detail }
        capture("appreciation_compose_button_tapped", formProps(props, formSessionId: formSessionId))
    }

    /// One share-screen event for PostHog.
    /// - Appear: omit `button` (`interaction` = `view`).
    /// - Control tap: set `button` / `button_label` (`interaction` = `tap`).
    /// `saveButton` is the compose CTA that opened this screen (`toolbar` / `footer`).
    static func appreciationShareScreenViewed(
        appreciationId: UUID,
        surface: String,
        source: String? = nil,
        saveButton: String? = nil,
        formSessionId: String? = nil,
        button: String? = nil,
        channel: String? = nil
    ) {
        var props: [String: Any] = [
            "appreciation_id": appreciationId.uuidString.lowercased(),
            "surface": surface,
            "interaction": button == nil ? "view" : "tap",
        ]
        if let source {
            props["source"] = source
            props["entry_button"] = source
        }
        if let saveButton, !saveButton.isEmpty {
            props["save_button"] = saveButton
        }
        if let button, !button.isEmpty {
            props["button"] = button
            props["button_label"] = button
        }
        if let channel, !channel.isEmpty {
            props["channel"] = channel
        }
        capture(
            "appreciation_share_screen_viewed",
            formProps(props, formSessionId: formSessionId)
        )
    }

    /// Post-send share screen: start a blank compose for a different recipient.
    static func appreciationShareThankSomeoneElseTapped(
        appreciationId: UUID,
        surface: String,
        source: String? = nil,
        saveButton: String? = nil,
        formSessionId: String? = nil
    ) {
        var props: [String: Any] = [
            "appreciation_id": appreciationId.uuidString.lowercased(),
            "surface": surface,
            "button": "thank_someone_else",
            "button_label": "Thank someone else",
        ]
        if let source {
            props["source"] = source
            props["entry_button"] = source
        }
        if let saveButton, !saveButton.isEmpty {
            props["save_button"] = saveButton
        }
        capture(
            "appreciation_share_thank_someone_else_tapped",
            formProps(props, formSessionId: formSessionId)
        )
    }

    /// Share-screen control tap — same event as the view, with `button` set.
    static func appreciationShareButtonTapped(
        button: String,
        surface: String,
        appreciationId: UUID,
        channel: String? = nil,
        source: String? = nil,
        saveButton: String? = nil,
        formSessionId: String? = nil
    ) {
        appreciationShareScreenViewed(
            appreciationId: appreciationId,
            surface: surface,
            source: source,
            saveButton: saveButton,
            formSessionId: formSessionId,
            button: button,
            channel: channel
        )
    }

    static func appreciationAIRewrite(tone: String = "warmer", formSessionId: String? = nil) {
        capture(
            "appreciation_ai_rewrite",
            formProps(["tone": tone], formSessionId: formSessionId)
        )
    }

    static func appreciationVoiceDictation(messageLength: Int, formSessionId: String? = nil) {
        capture(
            "appreciation_voice_dictation",
            formProps(["message_length": messageLength], formSessionId: formSessionId)
        )
    }

    /// Join keys shared with the web contract. `senderId` is `gratitudes.author_id`.
    /// `capture` adds `platform: "ios"` when the caller does not set it.
    /// Never put message text, names, or emails in these dictionaries.
    static func appreciationIdentity(gratitudeId: UUID, senderId: UUID) -> [String: Any] {
        [
            "gratitude_id": gratitudeId.uuidString.lowercased(),
            "sender_id": senderId.uuidString.lowercased(),
        ]
    }

    /// Once per gratitude id. Call only after a row is inserted.
    /// Re-saving that row uses `appreciationEdited`. A second create call
    /// that returns the same id (watch queue replay, retry) is dropped.
    static func appreciationSubmitted(
        gratitudeId: UUID,
        senderId: UUID,
        hasMedia: Bool,
        messageLength: Int,
        hasRecipient: Bool,
        toMember: Bool,
        recipientType: String,
        visibility: String,
        source: String?,
        campaign: String? = nil,
        campaignDay: Int? = nil,
        formSessionId: String? = nil,
        promptExperiment: String? = nil,
        promptVariant: String? = nil,
        saveButton: String? = nil
    ) {
        guard AppreciationSubmitTracking.claimCreated(gratitudeId) else { return }
        // Same claim that allows this one capture. Does not send the event again.
        FirstThanksSent.markSent()
        var props = appreciationIdentity(gratitudeId: gratitudeId, senderId: senderId)
        props["has_media"] = hasMedia
        props["message_length"] = messageLength
        props["has_recipient"] = hasRecipient
        props["to_member"] = toMember
        props["recipient_type"] = recipientType
        props["visibility"] = visibility
        if let source {
            props["source"] = source
            props["entry_button"] = source
        }
        if let saveButton, !saveButton.isEmpty {
            props["save_button"] = saveButton
        }
        if let campaign, !campaign.isEmpty {
            props["campaign"] = campaign
            if let campaignDay {
                props["campaign_day"] = campaignDay
            }
        }
        mergePromptExperiment(&props, experiment: promptExperiment, variant: promptVariant)
        capture("appreciation_submitted", formProps(props, formSessionId: formSessionId))
        if campaign == "six-for-2026" {
            capture("six26_sent", formProps(props, formSessionId: formSessionId))
        }
        if let source,
           source == "calendar_ai_suggestion"
            || source == "calendar_evening_nudge"
            || source == "notification_calendar_nudge" {
            calendarAIThankSent()
        }
    }

    /// A save of a thank-you that already existed. Not a send, so it does not
    /// touch the submit ledger. `source` is the compose entry (`edit_pending`,
    /// `edit_own`, `watch`, …). No message text, names, or emails.
    static func appreciationEdited(
        gratitudeId: UUID,
        senderId: UUID,
        source: String?,
        formSessionId: String? = nil,
        saveButton: String? = nil
    ) {
        var props = appreciationIdentity(gratitudeId: gratitudeId, senderId: senderId)
        if let source {
            props["source"] = source
            props["entry_button"] = source
        }
        if let saveButton, !saveButton.isEmpty {
            props["save_button"] = saveButton
        }
        capture("appreciation_edited", formProps(props, formSessionId: formSessionId))
    }

    /// `acceptedAsPrivate` is sent only when true (accept-as-private). A
    /// sender-private note accepted normally keeps `visibility` and omits the flag.
    ///
    /// `payItForwardEligible` is whether this accept will offer the nudge.
    /// `payItForwardSkipReason` is attached only when it will not (`already_resolved`).
    /// `parent_gratitude_id` is the accepted note — the parent of a later ripple.
    static func appreciationAccepted(
        gratitudeId: UUID,
        senderId: UUID,
        source: String,
        visibility: String,
        acceptedAsPrivate: Bool = false,
        payItForwardEligible: Bool,
        payItForwardSkipReason: String? = nil
    ) {
        var props = appreciationIdentity(gratitudeId: gratitudeId, senderId: senderId)
        props["source"] = source
        props["visibility"] = visibility
        props["app_version"] = appVersion
        props["parent_gratitude_id"] = gratitudeId.uuidString.lowercased()
        props["pay_it_forward_eligible"] = payItForwardEligible
        if !payItForwardEligible,
           let payItForwardSkipReason,
           !payItForwardSkipReason.isEmpty {
            props["pay_it_forward_skip_reason"] = payItForwardSkipReason
        }
        if acceptedAsPrivate {
            props["accepted_as_private"] = true
        }
        capture("appreciation_accepted", props)
    }

    /// Shared pay-it-forward properties. `capture` only enqueues with PostHog —
    /// callers must not await it or do any other work around these calls.
    static func payItForwardProperties(
        parentGratitudeId: UUID,
        surface: String? = nil,
        source: String? = nil
    ) -> [String: Any] {
        var props: [String: Any] = [
            "platform": "ios",
            "app_version": appVersion,
            "parent_gratitude_id": parentGratitudeId.uuidString.lowercased(),
        ]
        if let surface { props["surface"] = surface }
        if let source { props["source"] = source }
        return props
    }

    /// We committed to presenting the nudge. Not an impression.
    static func payItForwardOffered(
        parentGratitudeId: UUID,
        surface: String,
        source: String
    ) {
        capture(
            "pay_it_forward_offered",
            payItForwardProperties(
                parentGratitudeId: parentGratitudeId,
                surface: surface,
                source: source
            )
        )
    }

    /// The card is on screen. Call from `onAppear` only.
    static func payItForwardShown(
        parentGratitudeId: UUID,
        surface: String,
        source: String
    ) {
        capture(
            "pay_it_forward_shown",
            payItForwardProperties(
                parentGratitudeId: parentGratitudeId,
                surface: surface,
                source: source
            )
        )
    }

    static func payItForwardDismissed(
        parentGratitudeId: UUID,
        surface: String,
        source: String
    ) {
        capture(
            "pay_it_forward_dismissed",
            payItForwardProperties(
                parentGratitudeId: parentGratitudeId,
                surface: surface,
                source: source
            )
        )
    }

    static func payItForwardTapped(
        parentGratitudeId: UUID,
        surface: String,
        source: String,
        path: String? = nil
    ) {
        var props = payItForwardProperties(
            parentGratitudeId: parentGratitudeId,
            surface: surface,
            source: source
        )
        if let path, !path.isEmpty {
            props["path"] = path
        }
        capture("pay_it_forward_tapped", props)
    }

    static func appreciationDeclined(
        gratitudeId: UUID,
        senderId: UUID,
        source: String? = nil
    ) {
        var props = appreciationIdentity(gratitudeId: gratitudeId, senderId: senderId)
        if let source { props["source"] = source }
        capture("appreciation_declined", props)
    }

    /// Once per detail or claim screen. Callers guard re-renders; this does not
    /// read the network. `viewerEmail` / the appreciation's recipient email are
    /// compared for `viewer_role` only and are not sent as properties.
    static func appreciationViewed(
        _ gratitude: Gratitude,
        viewerId: UUID?,
        viewerEmail: String?,
        surface: String
    ) {
        var props = appreciationIdentity(
            gratitudeId: gratitude.id,
            senderId: gratitude.authorId
        )
        props["viewer_role"] = appreciationViewerRole(
            viewerId: viewerId,
            senderId: gratitude.authorId,
            recipientId: gratitude.recipientId,
            surface: surface,
            viewerEmail: viewerEmail,
            recipientEmail: gratitude.recipientEmail
        )
        props["surface"] = surface
        props["status"] = appreciationStatusLabel(gratitude.status)
        props["visibility"] = gratitude.visibility == .private ? "private" : "public"
        capture("appreciation_viewed", props)
    }

    /// No session → anonymous. Creator → sender. Recipient id, a detail-page
    /// email match against the address already on the row, or any other
    /// signed-in viewer on the claim screen → recipient. Otherwise other.
    static func appreciationViewerRole(
        viewerId: UUID?,
        senderId: UUID,
        recipientId: UUID?,
        surface: String,
        viewerEmail: String?,
        recipientEmail: String?
    ) -> String {
        guard let viewerId else { return "anonymous" }
        if viewerId == senderId { return "sender" }
        if let recipientId, viewerId == recipientId { return "recipient" }
        if surface == "detail", emailsMatch(viewerEmail, recipientEmail) {
            return "recipient"
        }
        if surface == "claim" { return "recipient" }
        return "other"
    }

    /// Database `rejected` is sent as `declined`. An unset status matches the
    /// pending draft state used elsewhere in the app.
    static func appreciationStatusLabel(_ status: GratitudeStatus?) -> String {
        switch status {
        case .accepted: "accepted"
        case .rejected: "declined"
        case .pending, .none: "pending"
        }
    }

    private static func emailsMatch(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs = normalizedEmail(lhs), let rhs = normalizedEmail(rhs) else { return false }
        return lhs == rhs
    }

    private static func normalizedEmail(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !value.isEmpty else { return nil }
        return value
    }

    /// External share actually completed (not merely opened, and not a cancelled sheet).
    /// `surface` is where the control lived (`success`, `deliver`, `pending`, `detail`, …).
    /// `buttonLabel` mirrors the visible control when it differs from `channel`.
    static func appreciationShared(
        appreciationId: UUID,
        channel: String,
        voice: String,
        hasCard: Bool,
        hasPhoto: Bool,
        surface: String? = nil,
        buttonLabel: String? = nil
    ) {
        var props: [String: Any] = [
            "appreciation_id": appreciationId.uuidString.lowercased(),
            "channel": channel,
            "voice": voice,
            "platform": "ios",
            "has_card": hasCard,
            "has_photo": hasPhoto,
        ]
        if let surface, !surface.isEmpty {
            props["surface"] = surface
        }
        if let buttonLabel, !buttonLabel.isEmpty {
            props["button"] = buttonLabel
            props["button_label"] = buttonLabel
        }
        capture("appreciation_shared", props)
    }

    /// Stats pride card shared via the system sheet (completed only).
    static func statsShared(streak: Int, channel: String, hasCard: Bool) {
        capture("stats_shared", [
            "streak": streak,
            "channel": channel,
            "platform": "ios",
            "has_card": hasCard,
        ])
    }

    /// `capture` only enqueues. Callers must not await this or flush PostHog.
    static func appreciationFailed(
        error: Error,
        source: String?,
        stage: String? = nil,
        attemptNumber: Int? = nil,
        httpStatus: Int? = nil,
        formSessionId: String? = nil
    ) {
        let failure = error as? AppreciationSendFailure
        let ns = (failure?.underlying ?? error) as NSError
        let raw = failure?.underlying.localizedDescription ?? error.localizedDescription
        var props: [String: Any] = [
            "error": String(raw.prefix(200)),
            "error_domain": ns.domain,
            "error_code": ns.code,
            "stage": stage ?? failure?.stage ?? "send",
            "attempt_number": attemptNumber ?? failure?.attemptNumber ?? 1,
        ]
        if let status = httpStatus ?? failure?.httpStatus {
            props["http_status"] = status
        }
        if let source { props["source"] = source }
        capture("appreciation_failed", formProps(props, formSessionId: formSessionId))
    }

    /// Fired when compose is dismissed without a successful send — key drop-off signal.
    static func appreciationFormAbandoned(
        source: String?,
        messageLength: Int,
        hasRecipient: Bool,
        toMember: Bool,
        recipientType: String,
        hasMedia: Bool,
        lastStep: String,
        secondsOpen: Int,
        priorErrorCount: Int,
        autopresented: Bool,
        formSessionId: String? = nil,
        promptExperiment: String? = nil,
        promptVariant: String? = nil
    ) {
        var props: [String: Any] = [
            "message_length": messageLength,
            "has_recipient": hasRecipient,
            "to_member": toMember,
            "recipient_type": recipientType,
            "has_media": hasMedia,
            "had_started_message": messageLength > 0,
            "last_step": lastStep,
            "seconds_open": max(0, secondsOpen),
            "prior_error_count": max(0, priorErrorCount),
            "autopresented": autopresented,
        ]
        if let source {
            props["source"] = source
            props["entry_button"] = source
        }
        mergePromptExperiment(&props, experiment: promptExperiment, variant: promptVariant)
        capture("appreciation_form_abandoned", formProps(props, formSessionId: formSessionId))
    }

    /// Draft funnel. Returns immediately; `capture` only enqueues. No draft text.
    static func captureDraftEvent(_ event: String, hasRecipient: Bool) {
        let props: [String: Any] = ["has_recipient": hasRecipient]
        Task { @MainActor in
            capture(event, props)
        }
    }

    private static func formProps(_ props: [String: Any], formSessionId: String?) -> [String: Any] {
        guard let formSessionId, !formSessionId.isEmpty else { return props }
        var props = props
        props["form_session_id"] = formSessionId
        return props
    }

    /// Attach sticky compose-open A/B ids. Never include message text.
    private static func mergePromptExperiment(
        _ props: inout [String: Any],
        experiment: String?,
        variant: String?
    ) {
        if let experiment, !experiment.isEmpty {
            props["prompt_experiment"] = experiment
        }
        if let variant, !variant.isEmpty {
            props["prompt_variant"] = variant
        }
    }
}
