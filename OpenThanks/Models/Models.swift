import Foundation

// Models mirror the verified `public` schema of project dsftvyuzmhlqadhbubgw.

extension Notification.Name {
    /// Posted with a `Gratitude` object after the recipient accepts.
    static let gratitudeAccepted = Notification.Name("openthanks.gratitudeAccepted")
    /// Posted with a `Gratitude` object after the signed-in user creates one.
    static let gratitudeCreated = Notification.Name("openthanks.gratitudeCreated")
    /// Posted with a `Profile` object after the signed-in user saves profile edits.
    static let profileDidUpdate = Notification.Name("openthanks.profileDidUpdate")
    /// Posted after the signed-in user blocks someone (object = blocked UUID).
    static let userDidBlock = Notification.Name("openthanks.userDidBlock")
}

struct Profile: Codable, Identifiable, Hashable {
    let id: UUID
    var fullName: String?
    var headline: String?
    var avatarUrl: String?
    var email: String?
    var username: String
    var phone: String?
    var favoriteNonprofitEin: String?
    var favoriteNonprofitName: String?
    var favoriteNonprofitWebsite: String?
    var favoriteNonprofitHeadline: String?

    enum CodingKeys: String, CodingKey {
        case id
        case fullName = "full_name"
        case headline
        case avatarUrl = "avatar_url"
        case email
        case username
        case phone
        case favoriteNonprofitEin = "favorite_nonprofit_ein"
        case favoriteNonprofitName = "favorite_nonprofit_name"
        case favoriteNonprofitWebsite = "favorite_nonprofit_website"
        case favoriteNonprofitHeadline = "favorite_nonprofit_headline"
    }

    /// Never blank — empty `full_name` falls back to @username (or "Someone").
    var displayName: String {
        let name = fullName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !name.isEmpty { return name }
        let handle = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !handle.isEmpty { return "@\(handle)" }
        return "Someone"
    }
    /// First name for compact “hearted by” summaries (matches the web UI).
    var firstName: String {
        let name = fullName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let first = name.split(whereSeparator: \.isWhitespace).first, !first.isEmpty {
            return String(first)
        }
        return displayName
    }
    var avatarURL: URL? { AppConfig.mediaURL(from: avatarUrl) }
    var webProfileURL: URL { AppConfig.webAppURL.appending(path: username) }
    /// Username is enough to enter the app; name is backfilled from Apple /
    /// Google / email when available and nudged softly on Profile if still empty.
    var isCompleteForApp: Bool {
        !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var needsDisplayName: Bool {
        let name = fullName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty
    }
}

enum GratitudeStatus: String, Codable { case pending, accepted, rejected }
enum GratitudeVisibility: String, Codable { case `public`, `private` }

struct Gratitude: Codable, Identifiable, Hashable {
    let id: UUID
    let authorId: UUID
    let recipientId: UUID?
    var message: String
    var mediaUrl: String?
    var mediaType: String?
    let createdAt: Date?
    let acceptedAt: Date?
    var status: GratitudeStatus?
    var visibility: GratitudeVisibility?
    /// True only when the recipient accepted a public appreciation as private.
    /// Nil when the column is absent (migration not applied yet).
    var acceptedAsPrivate: Bool? = nil
    var recipientEmail: String?
    var recipientPhone: String?
    var recipientName: String?
    var slug: String?
    var claimToken: UUID?
    /// Parent appreciation that inspired this send (pay-it-forward / ripple).
    var inspiredByGratitudeId: UUID?
    /// Claim notification delivery: sent | delivered | bounced | failed
    var recipientEmailStatus: String?
    var recipientEmailError: String?

    // Embedded relations (PostgREST resource embedding)
    var author: Profile?
    var recipient: Profile?
    var hearts: [CountHolder]?
    /// Parent post when selected with an `inspiredByParent` embed.
    /// Separate type — a recursive `Gratitude?` would give the struct infinite size.
    var inspiredByParent: InspiredParent?

    enum CodingKeys: String, CodingKey {
        case id
        case authorId = "author_id"
        case recipientId = "recipient_id"
        case message
        case mediaUrl = "media_url"
        case mediaType = "media_type"
        case createdAt = "created_at"
        case acceptedAt = "accepted_at"
        case status, visibility, slug
        case acceptedAsPrivate = "accepted_as_private"
        case recipientEmail = "recipient_email"
        case recipientPhone = "recipient_phone"
        case recipientName = "recipient_name"
        case claimToken = "claim_token"
        case inspiredByGratitudeId = "inspired_by_gratitude_id"
        case recipientEmailStatus = "recipient_email_status"
        case recipientEmailError = "recipient_email_error"
        case author, recipient, hearts
        case inspiredByParent
    }

    var emailDeliveryFailed: Bool {
        let status = recipientEmailStatus?.lowercased()
        return status == "bounced" || status == "failed"
    }

    /// Prefer acceptance date for listing/display; fall back to sent date.
    var displayDate: Date? { acceptedAt ?? createdAt }

    /// Sort key for accepted lists (newest acceptance first).
    var acceptanceSortDate: Date { acceptedAt ?? createdAt ?? .distantPast }

    var heartCount: Int { hearts?.first?.count ?? 0 }
    var recipientDisplayName: String {
        recipient?.displayName ?? recipientName ?? recipientEmail ?? recipientPhone ?? "Someone"
    }

    /// True when no recipient identity is set (typical Watch one-tap drafts).
    var hasNoRecipient: Bool {
        recipientId == nil
            && (recipientEmail ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (recipientPhone ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (recipientName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && recipient == nil
    }

    /// Author opening a note that isn’t published yet should get the edit/share
    /// screen (claim link, copy, text, email) instead of the read-only post.
    func authorShouldManage(viewerId: UUID?) -> Bool {
        guard let viewerId, authorId == viewerId else { return false }
        switch status {
        case .accepted, .rejected:
            return false
        case .pending, .none:
            return true
        }
    }

    /// First name for SMS/email share drafts — never an email address.
    var shareGreetingFirstName: String? {
        let candidates = [recipient?.fullName, recipientName]
        for raw in candidates {
            guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty,
                  !value.contains("@")
            else { continue }
            return value.split(separator: " ").first.map(String.init)
        }
        return nil
    }

    /// Email for mailto `To:` — only when we have a real address.
    var shareMailtoEmail: String? {
        let value = recipientEmail?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value, !value.isEmpty, value.contains("@") else { return nil }
        return value
    }

    /// Mailto subject when nudging the recipient to accept.
    /// Matches the appreciation message language when we can detect it.
    var pendingShareEmailSubject: String {
        PendingShareInviteCopy.emailSubject(
            isPrivate: visibility == .private,
            language: PendingShareInviteCopy.Language.detect(from: message)
        )
    }

    /// Invite copy without the claim URL — system share attaches the link via
    /// `LPLinkMetadata` so the sheet can show the OpenThanks icon.
    /// Wrapper text follows the note’s language (ES/FR/DE/PT/IT/RO/NL/EN).
    /// Computed at share time from `message`, so create and Pending share match.
    var pendingShareInviteCaption: String {
        PendingShareInviteCopy.inviteCaption(
            firstName: shareGreetingFirstName,
            preview: Self.pendingShareMessagePreview(message),
            isPrivate: visibility == .private,
            language: PendingShareInviteCopy.Language.detect(from: message)
        )
    }

    /// Body for Text / WhatsApp / Email when inviting the recipient.
    /// Mentions privacy when the sender marked the note private.
    func pendingShareInviteMessage(shareURL: URL) -> String {
        "\(pendingShareInviteCaption) \(shareURL.absoluteString)"
    }

    private static func pendingShareMessagePreview(_ message: String, maxChars: Int = 120) -> String? {
        let trimmed = message
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.count <= maxChars { return trimmed }
        let end = trimmed.index(trimmed.startIndex, offsetBy: maxChars)
        var slice = String(trimmed[..<end])
        if let lastSpace = slice.lastIndex(of: " "),
           slice.distance(from: slice.startIndex, to: lastSpace) > 40 {
            slice = String(slice[..<lastSpace])
        }
        return slice.trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    var mediaURL: URL? { AppConfig.mediaURL(from: mediaUrl) }

    /// Public post page on openthanks.com (matches the web app's route:
    /// /for/{slug}, falling back to /gratitude/{id}).
    var webURL: URL {
        if let slug, !slug.isEmpty {
            return AppConfig.webAppURL.appending(path: "for/\(slug)")
        }
        return AppConfig.webAppURL.appending(path: "gratitude/\(id.uuidString.lowercased())")
    }

    /// Claim page the recipient opens to accept a pending appreciation.
    var claimURL: URL? {
        guard let claimToken else { return nil }
        return AppConfig.webAppURL.appending(path: "claim/\(claimToken.uuidString.lowercased())")
    }

    /// Sender marked this public (or left visibility unset, which counts as public).
    var senderMarkedPublic: Bool { visibility != .private }

    /// Small lock label for a private appreciation.
    /// "Accepted privately" only when `accepted_as_private` is present and true.
    var privacyMarkTitle: String? {
        if acceptedAsPrivate == true { return "Accepted privately" }
        if visibility == .private { return "Private" }
        return nil
    }

    /// Whether `viewerId` is allowed to see this post: public posts are open,
    /// private ones only to their author and recipient.
    func isVisible(to viewerId: UUID?) -> Bool {
        if visibility != .private { return true }
        guard let viewerId else { return false }
        return authorId == viewerId || recipientId == viewerId
    }
}

/// Parent appreciation in a ripple chain (embed only — no nested parent).
struct InspiredParent: Codable, Identifiable, Hashable {
    let id: UUID
    let authorId: UUID
    let recipientId: UUID?
    var message: String?
    var visibility: GratitudeVisibility?
    var author: Profile?
    var recipient: Profile?

    enum CodingKeys: String, CodingKey {
        case id
        case authorId = "author_id"
        case recipientId = "recipient_id"
        case message, visibility, author, recipient
    }

    func isVisible(to viewerId: UUID?) -> Bool {
        if visibility != .private { return true }
        guard let viewerId else { return false }
        return authorId == viewerId || recipientId == viewerId
    }
}

struct CountHolder: Codable, Hashable { let count: Int }

/// Heart count shown next to the heart control.
///
/// The feed embed (`hearts(count)`) can lag behind a just-written heart or be
/// missing on some navigation paths, while `isHearted` and the hearters list
/// load from live queries. Prefer the highest signal so the badge never says
/// `0` while the heart is filled or an avatar is visible.
enum HeartCountDisplay {
    static func resolve(embedded: Int, live: Int = 0, viewerHasHearted: Bool = false) -> Int {
        max(embedded, live, viewerHasHearted ? 1 : 0)
    }
}

struct NewGratitude: Encodable {
    let authorId: UUID
    let message: String
    var recipientEmail: String?
    var recipientPhone: String?
    var recipientName: String?
    var recipientId: UUID? = nil
    let visibility: String
    let mediaUrl: String?
    let mediaType: String?
    let source: String
    /// Parent appreciation for pay-it-forward / ripple attribution.
    var inspiredByGratitudeId: UUID? = nil

    enum CodingKeys: String, CodingKey {
        case authorId = "author_id"
        case message
        case recipientEmail = "recipient_email"
        case recipientPhone = "recipient_phone"
        case recipientName = "recipient_name"
        case recipientId = "recipient_id"
        case visibility
        case mediaUrl = "media_url"
        case mediaType = "media_type"
        case source
        case inspiredByGratitudeId = "inspired_by_gratitude_id"
    }
}

/// Partial update for an existing appreciation (pending edits).
struct GratitudeUpdate: Encodable {
    var message: String
    var recipientEmail: String?
    var recipientPhone: String?
    var recipientName: String?
    /// Existing member. Nil clears a previous link when the sender picks someone else.
    var recipientId: UUID?
    var visibility: String
    var mediaUrl: String?
    var mediaType: String?

    enum CodingKeys: String, CodingKey {
        case message
        case recipientEmail = "recipient_email"
        case recipientPhone = "recipient_phone"
        case recipientName = "recipient_name"
        case recipientId = "recipient_id"
        case visibility
        case mediaUrl = "media_url"
        case mediaType = "media_type"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(message, forKey: .message)
        try c.encode(recipientEmail, forKey: .recipientEmail)
        try c.encode(recipientPhone, forKey: .recipientPhone)
        try c.encode(recipientName, forKey: .recipientName)
        try c.encode(recipientId?.uuidString.lowercased(), forKey: .recipientId)
        try c.encode(visibility, forKey: .visibility)
        try c.encode(mediaUrl, forKey: .mediaUrl)
        try c.encode(mediaType, forKey: .mediaType)
    }
}

struct AppNotification: Codable, Identifiable, Hashable {
    let id: UUID
    let userId: UUID
    let type: String
    let gratitudeId: UUID?
    let fromUserId: UUID?
    var read: Bool?
    let createdAt: Date?
    var fromUser: Profile?

    enum CodingKeys: String, CodingKey {
        case id
        case userId = "user_id"
        case type
        case gratitudeId = "gratitude_id"
        case fromUserId = "from_user_id"
        case read
        case createdAt = "created_at"
        case fromUser = "from_user"
    }

    var verb: String {
        switch type {
        case "gratitude_pending":
            return "🙏 shared appreciation for you"
        case "gratitude_received":
            return "✅ accepted your appreciation"
        case "heart_received", "heart", "reaction":
            return "❤️ hearted a thank-you you're part of"
        case "gratitude_friday":
            let date = createdAt ?? Date()
            let prompt = FridayPrompts.prompt(for: date)
            return "\(prompt.emoji) \(prompt.headline)"
        case "pay_it_forward_reminder":
            return "🫶 Ready to pay it forward?"
        case "reply":
            return "💬 replied to your appreciation"
        case "competition_winner":
            return ""
        case "email_bounced":
            return "⚠️ Your appreciation email couldn't be delivered — the address may be invalid. Share the claim link instead."
        case "calendar_gratitude_nudge":
            if let item = CalendarThankSuggestionStore.suggestion(id: id) {
                let meeting = item.meetingTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if meeting.isEmpty {
                    return "🤝 You met today — send a quick thanks?"
                }
                let short = meeting.count <= 40 ? meeting : String(meeting.prefix(37)) + "…"
                return "🤝 You met about \(short) — send a quick thanks?"
            }
            return "🤝 Someone to thank from today"
        default:
            return type.replacingOccurrences(of: "_", with: " ")
        }
    }

    /// Winner copy comes only from remote `winnerNotifyBody`. Empty remote copy
    /// stays blank. Stale "$30" / classroom challenge text is still suppressed.
    var displayVerb: String {
        if type == "competition_winner" {
            let body = CompetitionConfigService.cached.winnerNotifyBody
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty, !Self.isRetiredChallengeCopy(body) {
                return body.hasPrefix("🏆") ? body : "🏆 \(body)"
            }
            return ""
        }
        return verb
    }

    private static func isRetiredChallengeCopy(_ text: String) -> Bool {
        let folded = text.lowercased()
        return folded.contains("$30") || folded.contains("classroom")
    }
}

struct ProfileStats {
    var sent = 0
    var received = 0
    var inspired = 0   // distinct people who hearted accepted posts you sent or received (excl. self)
    /// Accepted thanks that were inspired by an appreciation involving this profile.
    var ripplesPassedOn = 0
}

/// "Inspired" / Ripple tab — a heart on a post you sent or received.
struct Inspiration: Codable, Identifiable, Hashable {
    let id: UUID
    let createdAt: Date?
    var user: Profile?
    var gratitude: Gratitude?

    enum CodingKeys: String, CodingKey {
        case id
        case createdAt = "created_at"
        case user, gratitude
    }
}

/// Search result from the web app's nonprofit lookup
/// (openthanks.com/api/nonprofits/search, ProPublica-backed).
struct NonprofitOrg: Decodable, Identifiable, Hashable {
    let ein: Int
    let strein: String
    let name: String
    let subName: String?
    let city: String?
    let state: String?
    let website: String?

    enum CodingKeys: String, CodingKey {
        case ein, strein, name, city, state, website
        case subName = "sub_name"
    }

    var id: Int { ein }
    var location: String? {
        let parts = [city, state].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

extension Error {
    /// SwiftUI `.refreshable` / `.task` cancellation — not a real failure.
    var isCancellation: Bool {
        self is CancellationError || (self as? URLError)?.code == .cancelled
    }
}
