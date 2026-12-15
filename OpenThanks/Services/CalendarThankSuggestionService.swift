import Foundation

/// Shared “is this calendar person me?” checks for server + on-device nudges.
enum CalendarSelfIdentity {
    /// First + last only. Single-token names are too ambiguous to treat as self.
    static func normalizedFullName(_ name: String?) -> String? {
        let parts = (name ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split { $0.isWhitespace }
            .map(String.init)
            .filter { !$0.isEmpty }
        guard parts.count >= 2 else { return nil }
        let joined = parts.joined(separator: " ")
        return joined.count >= 3 ? joined : nil
    }

    static func matchesFullName(_ candidate: String?, selfFullName: String?) -> Bool {
        guard let selfFullName,
              let candidate = normalizedFullName(candidate)
        else { return false }
        return candidate == selfFullName
    }

    static func emailLocalPart(_ email: String?) -> String? {
        guard let email = email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              email.contains("@")
        else { return nil }
        let local = String(email.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return local.count >= 2 ? local : nil
    }

    /// Local-parts that still mean “me” for alternate addresses (flaviu@…, flsimihaian@…).
    static func selfLocalParts(emails: Set<String>, fullName: String?) -> Set<String> {
        var locals = Set(emails.compactMap(emailLocalPart))
        guard let name = normalizedFullName(fullName) else { return locals }
        let parts = name.split(separator: " ").map(String.init)
        guard let first = parts.first, let last = parts.last,
              first.count >= 2, last.count >= 2
        else { return locals }
        locals.insert(first)
        locals.insert("\(first)\(last)")
        locals.insert("\(first).\(last)")
        locals.insert("\(first)_\(last)")
        locals.insert("\(first.prefix(1))\(last)")
        locals.insert("\(first.prefix(2))\(last)")
        return locals
    }

    static func isSelfEmail(_ email: String?, selfEmails: Set<String>, selfFullName: String?) -> Bool {
        guard let normalized = email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              normalized.contains("@")
        else { return false }
        if selfEmails.contains(normalized) { return true }
        let locals = selfLocalParts(emails: selfEmails, fullName: selfFullName)
        guard let local = emailLocalPart(normalized) else { return false }
        return locals.contains(local)
    }
}

/// Prefers server AI suggestions; falls back to on-device today-only ranking while backfilling.
enum CalendarThankSuggestionService {
    /// Best available nudge for scheduling / Home.
    static func resolveNudge(
        for day: Date = Date(),
        authorId: UUID?,
        selfEmails: Set<String> = [],
        selfFullName: String? = nil,
        now: Date = Date()
    ) async -> GratitudeNudge? {
        let normalizedSelf = Set(selfEmails.map { $0.lowercased() })
        let normalizedSelfName = CalendarSelfIdentity.normalizedFullName(selfFullName)

        if CalendarServerSyncConsent.hasConsented {
            if let server = try? await CalendarServerAPI.todaySuggestion() {
                if let suggestion = usableServerSuggestion(
                    server.suggestion,
                    selfEmails: normalizedSelf,
                    selfFullName: normalizedSelfName,
                    now: now
                ) {
                    Analytics.calendarAISuggested(source: suggestion.source ?? "server")
                    return CalendarServerAPI.asNudge(suggestion, day: day)
                }

                // Today's row is suppressed, self, or missing — ask the server for someone else.
                var exclude: [String] = []
                if let key = server.suggestion?.person_key {
                    exclude.append(key)
                }
                if let refreshed = try? await CalendarServerAPI.refreshSuggestion(
                    excludePersonKeys: exclude
                ),
                   let suggestion = usableServerSuggestion(
                    refreshed,
                    selfEmails: normalizedSelf,
                    selfFullName: normalizedSelfName,
                    now: now
                   ) {
                    Analytics.calendarAISuggested(source: suggestion.source ?? "server_refresh")
                    return CalendarServerAPI.asNudge(suggestion, day: day)
                }
            }
            // While backfilling, keep on-device today-only fallback.
        }

        return await GratitudeOpportunityRanker.pickNudge(
            for: day,
            authorId: authorId,
            selfEmails: selfEmails,
            selfFullName: selfFullName,
            now: now
        )
    }

    private static func usableServerSuggestion(
        _ suggestion: CalendarServerAPI.Suggestion?,
        selfEmails: Set<String>,
        selfFullName: String?,
        now: Date
    ) -> CalendarServerAPI.Suggestion? {
        guard let suggestion = CalendarSuggestionSuppressStore.visibleSuggestion(suggestion, now: now)
        else { return nil }
        if CalendarSelfIdentity.isSelfEmail(
            suggestion.person_email,
            selfEmails: selfEmails,
            selfFullName: selfFullName
        ) {
            return nil
        }
        if suggestion.person_key.lowercased().hasPrefix("email:") {
            let email = String(suggestion.person_key.dropFirst("email:".count)).lowercased()
            if CalendarSelfIdentity.isSelfEmail(
                email,
                selfEmails: selfEmails,
                selfFullName: selfFullName
            ) {
                return nil
            }
        }
        if CalendarSelfIdentity.matchesFullName(suggestion.person_name, selfFullName: selfFullName) {
            return nil
        }
        if suggestion.person_key.lowercased().hasPrefix("name:") {
            let keyName = String(suggestion.person_key.dropFirst("name:".count))
            if CalendarSelfIdentity.matchesFullName(keyName, selfFullName: selfFullName) {
                return nil
            }
        }
        return suggestion
    }

    @MainActor
    static func openCompose(from suggestion: CalendarServerAPI.Suggestion) {
        let recipient = suggestion.person_email?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = suggestion.person_name.trimmingCharacters(in: .whitespacesAndNewlines)
        ComposeLaunchBridge.shared.queue(
            recipientName: (recipient?.isEmpty == false) ? recipient : name,
            message: suggestion.draft,
            analyticsSource: "calendar_ai_suggestion"
        )
        CalendarSuggestionSuppressStore.suppress(suggestion)
        Task { await CalendarServerAPI.consumeSuggestion(id: suggestion.id) }
        Analytics.calendarAIThankOpened()
    }

    /// Home X — hide for today / cooldown and mark consumed so reloads don't resurrect them.
    @MainActor
    static func dismiss(_ suggestion: CalendarServerAPI.Suggestion) {
        CalendarSuggestionSuppressStore.suppress(suggestion)
        CalendarThankSuggestionStore.remove(on: Date())
        Task { await CalendarServerAPI.consumeSuggestion(id: suggestion.id) }
        Analytics.capture("calendar_ai_suggestion_dismissed", [
            "for_day": suggestion.for_day,
            "source": suggestion.source ?? "server",
        ])
    }
}
