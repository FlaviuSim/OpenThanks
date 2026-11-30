import CryptoKit
import Foundation
import Supabase

/// Stable idempotency key for create retries (same payload → same key).
private func idempotencyKey(from seed: String) -> String {
    let digest = SHA256.hash(data: Data(seed.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
}

/// A send reached the network (or the server answered) and the draft should stay.
/// `underlying` is the Cocoa, URL, or HTTP error PostHog records.
struct AppreciationSendFailure: LocalizedError {
    let message: String
    let stage: String
    let attemptNumber: Int
    let httpStatus: Int?
    let underlying: Error

    var errorDescription: String? { message }

    static func wrapping(
        _ error: Error,
        stage: String,
        attemptNumber: Int,
        httpStatus: Int? = nil
    ) -> AppreciationSendFailure {
        let ns = error as NSError
        let status = httpStatus ?? (
            ns.domain == "OpenThanks" && (100..<600).contains(ns.code) ? ns.code : nil
        )
        return AppreciationSendFailure(
            message: userFacingAppreciationSendMessage(for: error),
            stage: stage,
            attemptNumber: attemptNumber,
            httpStatus: status,
            underlying: error
        )
    }
}

private let retryableURLErrorCodes: Set<URLError.Code> = [
    .timedOut,
    .networkConnectionLost,
    .notConnectedToInternet,
    .cannotConnectToHost,
    .cannotFindHost,
    .dnsLookupFailed,
    .cannotLoadFromNetwork,
    .internationalRoamingOff,
    .callIsActive,
    .dataNotAllowed,
]

private func isRetryableNetworkError(_ error: Error) -> Bool {
    if let failure = error as? AppreciationSendFailure {
        return isRetryableNetworkError(failure.underlying)
    }
    let ns = error as NSError
    guard ns.domain == NSURLErrorDomain else { return false }
    return retryableURLErrorCodes.contains(URLError.Code(rawValue: ns.code))
}

func userFacingAppreciationSendMessage(for error: Error) -> String {
    if isRetryableNetworkError(error) {
        return "No connection. Your draft is still here."
    }
    let ns = error as NSError
    let raw = ns.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = raw.lowercased()
    if ns.domain == NSCocoaErrorDomain && (ns.code == 3840 || ns.code == 4864)
        || lower.contains("correct format")
        || lower.contains("couldn’t be read")
        || lower.contains("couldn't be read") {
        return "Couldn't confirm the send. Your draft is still here."
    }
    if lower.contains("only the recipient can accept")
        || lower.contains("failed to create gratitude")
        || lower.contains("couldn't create the appreciation")
        || lower.contains("couldn’t create the appreciation") {
        return "Couldn't send this appreciation. Your draft is still here."
    }
    if raw.isEmpty || lower.hasPrefix("the operation couldn") {
        return "Couldn't send this appreciation. Your draft is still here."
    }
    if lower.contains("draft") { return raw }
    return raw + " Your draft is still here."
}

/// All PostgREST access. Column and relationship names are taken verbatim
/// from the live schema (FK constraints: gratitudes_author_id_fkey,
/// gratitudes_recipient_id_fkey), so embeds resolve unambiguously.
enum GratitudeService {

    private static let feedSelect = """
    *,
    author:profiles!gratitudes_author_id_fkey(*),
    recipient:profiles!gratitudes_recipient_id_fkey(*),
    hearts(count)
    """

    /// Feed select plus parent appreciation for ripple / pay-it-forward chains.
    /// Use column embed `inspired_by_gratitude_id(...)` — PostgREST often fails to
    /// resolve self-FK constraint hints (`gratitudes!…_fkey`) with PGRST200.
    private static let rippleSelect = """
    *,
    author:profiles!gratitudes_author_id_fkey(*),
    recipient:profiles!gratitudes_recipient_id_fkey(*),
    hearts(count),
    inspiredByParent:inspired_by_gratitude_id(
        *,
        author:profiles!gratitudes_author_id_fkey(*),
        recipient:profiles!gratitudes_recipient_id_fkey(*)
    )
    """

    // MARK: Feeds

    /// Page size for feed and profile appreciation lists.
    static let listPageSize = 20

    /// One cursor page of appreciations (`hasMore` when a further page exists).
    struct GratitudePage: Sendable {
        let items: [Gratitude]
        let hasMore: Bool
    }

    /// World feed: public, accepted appreciations, newest accepted first.
    /// A recipient who accepts a public appreciation as private sets
    /// `visibility` to `private`, so this filter keeps it out of the feed.
    /// Do not filter on `accepted_as_private` — visibility is the source of truth.
    /// Pass `before` (oldest `accepted_at` already shown) to load the next page.
    static func worldFeed(limit: Int = listPageSize, before: Date? = nil) async throws -> GratitudePage {
        // Match web: public + legacy null visibility (not private).
        var query = supabase.from("gratitudes")
            .select(feedSelect)
            .or(visibilityOrFilter(viewerId: nil))
            .eq("status", value: "accepted")
        if let before {
            query = query.lt("accepted_at", value: before.ISO8601Format())
        }
        let rows: [Gratitude] = try await query
            .order("accepted_at", ascending: false)
            .limit(limit + 1)
            .execute().value
        return page(from: rows, limit: limit)
    }

    /// Personal (“My”) feed: accepted appreciations from your circle —
    /// people who thanked you, people you thanked, and people whose posts you
    /// hearted — matching web `getRelevantUserIds`. World feed stays everyone.
    /// Private posts still only appear when you are the author or recipient.
    /// Pass `before` to load older pages.
    static func personalFeed(
        userId: UUID,
        limit: Int = listPageSize,
        before: Date? = nil
    ) async throws -> GratitudePage {
        let relevantIds = try await personalFeedRelevantUserIds(userId: userId)
        let list = relevantIds.map { $0.uuidString.lowercased() }.joined(separator: ",")
        var query = supabase.from("gratitudes")
            .select(feedSelect)
            .eq("status", value: "accepted")
            .or("author_id.in.(\(list)),recipient_id.in.(\(list))")
            .or(visibilityOrFilter(viewerId: userId))
        if let before {
            query = query.lt("accepted_at", value: before.ISO8601Format())
        }
        let rows: [Gratitude] = try await query
            .order("accepted_at", ascending: false)
            .limit(limit + 1)
            .execute().value
        // Belt-and-suspenders: visibility is in the query, but keep client filter.
        let visible = rows.filter { $0.isVisible(to: userId) }
        return page(from: visible, limit: limit, rawCount: rows.count)
    }

    /// Public rows, plus private rows the viewer authored or received.
    private static func visibilityOrFilter(viewerId: UUID?) -> String {
        if let viewerId {
            let id = viewerId.uuidString.lowercased()
            return "visibility.eq.public,visibility.is.null,author_id.eq.\(id),recipient_id.eq.\(id)"
        }
        return "visibility.eq.public,visibility.is.null"
    }

    private static func page(
        from rows: [Gratitude],
        limit: Int,
        rawCount: Int? = nil
    ) -> GratitudePage {
        let hasMore = (rawCount ?? rows.count) > limit
        return GratitudePage(items: Array(rows.prefix(limit)), hasMore: hasMore)
    }

    /// User IDs for My Feed: self + thank connections + people on posts I hearted.
    private static func personalFeedRelevantUserIds(userId: UUID) async throws -> [UUID] {
        var relevant = Set<UUID>([userId])

        struct Edge: Decodable {
            let authorId: UUID?
            let recipientId: UUID?
            enum CodingKeys: String, CodingKey {
                case authorId = "author_id"
                case recipientId = "recipient_id"
            }
        }

        let mine: [Edge] = try await supabase.from("gratitudes")
            .select("author_id, recipient_id")
            .or("author_id.eq.\(userId.uuidString),recipient_id.eq.\(userId.uuidString)")
            .execute().value
        for g in mine {
            if g.authorId == userId, let other = g.recipientId { relevant.insert(other) }
            if g.recipientId == userId, let other = g.authorId { relevant.insert(other) }
        }

        struct HeartRow: Decodable {
            let gratitudeId: UUID
            enum CodingKeys: String, CodingKey { case gratitudeId = "gratitude_id" }
        }
        let hearts: [HeartRow] = (try? await supabase.from("hearts")
            .select("gratitude_id")
            .eq("user_id", value: userId)
            .limit(500)
            .execute().value) ?? []
        let heartedIds = hearts.map(\.gratitudeId)
        if !heartedIds.isEmpty {
            let heartedPosts: [Edge] = try await supabase.from("gratitudes")
                .select("author_id, recipient_id")
                .in("id", values: heartedIds.map { $0.uuidString.lowercased() })
                .execute().value
            for g in heartedPosts {
                if let id = g.authorId { relevant.insert(id) }
                if let id = g.recipientId { relevant.insert(id) }
            }
        }

        return Array(relevant)
    }

    static func pending(authorId: UUID) async throws -> [Gratitude] {
        try await supabase.from("gratitudes")
            .select(feedSelect)
            .eq("author_id", value: authorId)
            .eq("status", value: "pending")
            .order("created_at", ascending: false)
            .execute().value
    }

    /// Lightweight count for pending banners — no embeds.
    static func pendingCount(authorId: UUID) async throws -> Int {
        try await supabase.from("gratitudes")
            .select("id", head: true, count: .exact)
            .eq("author_id", value: authorId)
            .eq("status", value: "pending")
            .execute().count ?? 0
    }

    /// Pending appreciations the signed-in user still needs to accept
    /// (matched by recipient id, email, or phone — not ones they authored).
    static func pendingToAccept(
        userId: UUID,
        email: String?,
        phone: String?
    ) async throws -> [Gratitude] {
        var clauses = ["recipient_id.eq.\(userId.uuidString)"]
        if let email, !email.isEmpty {
            clauses.append("recipient_email.eq.\(email.lowercased())")
        }
        if let phone, !phone.isEmpty {
            clauses.append("recipient_phone.eq.\(phone)")
        }

        let rows: [Gratitude] = try await supabase.from("gratitudes")
            .select(feedSelect)
            .eq("status", value: "pending")
            .neq("author_id", value: userId)
            .or(clauses.joined(separator: ","))
            .order("created_at", ascending: false)
            .execute().value

        // De-dupe if multiple clauses match the same row.
        var seen = Set<UUID>()
        return rows.filter { seen.insert($0.id).inserted }
    }

    /// Count of pending appreciations waiting for this user (widget snapshot).
    static func pendingToAcceptCount(
        userId: UUID,
        email: String? = nil,
        phone: String? = nil
    ) async throws -> Int {
        try await pendingToAccept(userId: userId, email: email, phone: phone).count
    }

    /// Any thank-you this user authored, including ones still pending.
    /// Used to hide the first-thanks card when the send happened on another device.
    static func authoredCount(authorId: UUID) async throws -> Int {
        try await supabase.from("gratitudes")
            .select("id", head: true, count: .exact)
            .eq("author_id", value: authorId)
            .execute().count ?? 0
    }

    /// How many appreciations this user authored since the start of the calendar month.
    static func sentThisMonth(authorId: UUID) async throws -> Int {
        let start = Calendar.current.date(
            from: Calendar.current.dateComponents([.year, .month], from: Date())
        ) ?? Date()
        return try await supabase.from("gratitudes")
            .select("id", head: true, count: .exact)
            .eq("author_id", value: authorId)
            .gte("created_at", value: start.ISO8601Format())
            .execute().count ?? 0
    }

    /// Lightweight sent rows for Stats streaks / competition eligibility.
    static func sentActivity(
        authorId: UUID,
        since: Date,
        limit: Int = 500
    ) async throws -> [SentActivity] {
        try await supabase.from("gratitudes")
            .select("id, created_at, source, status, recipient_id, author_id")
            .eq("author_id", value: authorId)
            .gte("created_at", value: since.ISO8601Format())
            .order("created_at", ascending: false)
            .limit(limit)
            .execute()
            .value
    }

    /// One thank-you that fills (or could fill) a Six for '26 slot.
    struct SixFor2026SlotEntry: Identifiable, Sendable, Equatable, Hashable {
        enum Kind: String, Sendable {
            case counted
            case pending
        }

        let id: UUID
        let kind: Kind
        let recipientLabel: String
        /// Calendar day in America/New_York (yyyy-MM-dd).
        let dayYMD: String
        let createdAt: Date?
    }

    struct SixFor2026Progress: Sendable {
        var qualified: Int
        var hasNonprofit: Bool
        var finisherRank: Int?
        var finisherStatus: String?
        /// Public-accepted slots that already count (max 6), in qualification order.
        var counted: [SixFor2026SlotEntry]
        /// Pending public sends that would count once accepted (unique day + person vs counted).
        var pending: [SixFor2026SlotEntry]
    }

    struct SixFor2026ClaimResult: Sendable {
        var ok: Bool
        var rank: Int?
        var status: String?
        var poolFull: Bool
        var message: String?
    }

    /// Public-accepted Dec qualifications via `six_for_2026_qualifying_ids`,
    /// plus pending public sends that would still claim an open slot.
    static func sixFor2026Progress(authorId: UUID) async throws -> SixFor2026Progress {
        let ids: [UUID] = try await supabase
            .rpc("six_for_2026_qualifying_ids", params: ["p_user_id": authorId.uuidString])
            .execute()
            .value

        struct NonprofitRow: Decodable {
            let favoriteNonprofitName: String?
            enum CodingKeys: String, CodingKey {
                case favoriteNonprofitName = "favorite_nonprofit_name"
            }
        }
        let profile: NonprofitRow? = try? await supabase
            .from("profiles")
            .select("favorite_nonprofit_name")
            .eq("id", value: authorId)
            .limit(1)
            .single()
            .execute()
            .value

        struct FinisherRow: Decodable {
            let rank: Int?
            let status: String?
        }
        let finisher: FinisherRow? = try? await supabase
            .from("campaign_finishers")
            .select("rank, status")
            .eq("campaign_id", value: "six-for-2026")
            .eq("user_id", value: authorId)
            .limit(1)
            .single()
            .execute()
            .value

        let slots = try await sixFor2026SlotEntries(authorId: authorId, qualifyingIds: ids)

        return SixFor2026Progress(
            qualified: ids.count,
            hasNonprofit: !(profile?.favoriteNonprofitName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true),
            finisherRank: finisher?.rank,
            finisherStatus: finisher?.status,
            counted: slots.counted,
            pending: slots.pending
        )
    }

    /// Hydrates qualifying IDs and finds pending public Dec sends that would still count.
    private static func sixFor2026SlotEntries(
        authorId: UUID,
        qualifyingIds: [UUID]
    ) async throws -> (counted: [SixFor2026SlotEntry], pending: [SixFor2026SlotEntry]) {
        struct RecipientEmbed: Decodable {
            let fullName: String?
            let username: String?
            enum CodingKeys: String, CodingKey {
                case fullName = "full_name"
                case username
            }
        }
        struct Row: Decodable {
            let id: UUID
            let createdAt: Date?
            let status: String?
            let visibility: String?
            let acceptedAsPrivate: Bool?
            let recipientId: UUID?
            let recipientEmail: String?
            let recipientPhone: String?
            let recipientName: String?
            let recipient: RecipientEmbed?
            enum CodingKeys: String, CodingKey {
                case id
                case createdAt = "created_at"
                case status, visibility
                case acceptedAsPrivate = "accepted_as_private"
                case recipientId = "recipient_id"
                case recipientEmail = "recipient_email"
                case recipientPhone = "recipient_phone"
                case recipientName = "recipient_name"
                case recipient
            }
        }

        // Match SQL window: Dec 1 00:00 ET → Jan 1 00:00 ET (as UTC bounds).
        var et = Calendar(identifier: .gregorian)
        et.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        var startParts = DateComponents()
        startParts.year = 2026
        startParts.month = 12
        startParts.day = 1
        startParts.hour = 0
        startParts.minute = 0
        startParts.second = 0
        var endParts = DateComponents()
        endParts.year = 2027
        endParts.month = 1
        endParts.day = 1
        endParts.hour = 0
        endParts.minute = 0
        endParts.second = 0
        guard let windowStart = et.date(from: startParts),
              let windowEnd = et.date(from: endParts)
        else {
            return ([], [])
        }

        let rows: [Row] = try await supabase
            .from("gratitudes")
            .select(
                """
                id, created_at, status, visibility, accepted_as_private,
                recipient_id, recipient_email, recipient_phone, recipient_name,
                recipient:profiles!recipient_id(full_name, username)
                """
            )
            .eq("author_id", value: authorId)
            .gte("created_at", value: windowStart.ISO8601Format())
            .lt("created_at", value: windowEnd.ISO8601Format())
            .in("status", values: ["accepted", "pending"])
            .order("created_at", ascending: true)
            .limit(200)
            .execute()
            .value

        let byId = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        let dayFormatter = DateFormatter()
        dayFormatter.calendar = et
        dayFormatter.timeZone = et.timeZone
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.dateFormat = "yyyy-MM-dd"

        func recipientKey(_ row: Row) -> String? {
            if let id = row.recipientId { return id.uuidString.lowercased() }
            let email = row.recipientEmail?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let email, !email.isEmpty { return email }
            let phone = row.recipientPhone?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let phone, !phone.isEmpty { return phone }
            let name = row.recipientName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let name, !name.isEmpty { return name }
            let profileName = row.recipient?.fullName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let profileName, !profileName.isEmpty { return profileName }
            return nil
        }

        func label(_ row: Row) -> String {
            if let name = row.recipient?.fullName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                return name
            }
            if let name = row.recipientName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                return name
            }
            if let email = row.recipientEmail?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty {
                return email
            }
            if let phone = row.recipientPhone?.trimmingCharacters(in: .whitespacesAndNewlines), !phone.isEmpty {
                return phone
            }
            if let username = row.recipient?.username?.trimmingCharacters(in: .whitespacesAndNewlines), !username.isEmpty {
                return "@\(username)"
            }
            return "Someone"
        }

        func entry(from row: Row, kind: SixFor2026SlotEntry.Kind) -> SixFor2026SlotEntry? {
            guard let created = row.createdAt else { return nil }
            return SixFor2026SlotEntry(
                id: row.id,
                kind: kind,
                recipientLabel: label(row),
                dayYMD: dayFormatter.string(from: created),
                createdAt: created
            )
        }

        var counted: [SixFor2026SlotEntry] = []
        counted.reserveCapacity(qualifyingIds.count)
        for id in qualifyingIds {
            guard let row = byId[id], let item = entry(from: row, kind: .counted) else { continue }
            counted.append(item)
        }

        var usedDays = Set(counted.map(\.dayYMD))
        var usedKeys = Set(qualifyingIds.compactMap { byId[$0] }.compactMap(recipientKey))
        var pending: [SixFor2026SlotEntry] = []
        let openSlots = max(0, 6 - counted.count)

        for row in rows {
            guard pending.count < openSlots else { break }
            guard (row.status ?? "").lowercased() == "pending" else { continue }
            guard (row.visibility ?? "public").lowercased() == "public" else { continue }
            guard row.acceptedAsPrivate != true else { continue }
            guard let key = recipientKey(row) else { continue }
            guard let item = entry(from: row, kind: .pending) else { continue }
            if usedDays.contains(item.dayYMD) { continue }
            if usedKeys.contains(key) { continue }
            usedDays.insert(item.dayYMD)
            usedKeys.insert(key)
            pending.append(item)
        }

        return (counted, pending)
    }

    static func claimSixFor2026Finisher() async throws -> SixFor2026ClaimResult {
        struct Payload: Decodable {
            let ok: Bool?
            let rank: Int?
            let status: String?
            let poolFull: Bool?
            let message: String?
            let error: String?
        }
        let payload: Payload = try await supabase
            .rpc("claim_six_for_2026_finisher")
            .execute()
            .value
        return SixFor2026ClaimResult(
            ok: payload.ok ?? false,
            rank: payload.rank,
            status: payload.status,
            poolFull: payload.poolFull ?? false,
            message: payload.message ?? payload.error
        )
    }

    /// Accepted appreciations sent by a user, restricted to what `viewerId`
    /// may see: public posts, plus private ones the viewer is party to.
    /// Pass `before` (oldest `accepted_at` already shown) for the next page.
    static func sentBy(
        userId: UUID,
        viewerId: UUID?,
        limit: Int = listPageSize,
        before: Date? = nil
    ) async throws -> GratitudePage {
        var query = supabase.from("gratitudes")
            .select(feedSelect)
            .eq("author_id", value: userId)
            .eq("status", value: "accepted")
            .or(visibilityOrFilter(viewerId: viewerId))
        if let before {
            query = query.lt("accepted_at", value: before.ISO8601Format())
        }
        let rows: [Gratitude] = try await query
            .order("accepted_at", ascending: false)
            .limit(limit + 1)
            .execute().value
        let visible = rows.filter { $0.isVisible(to: viewerId) }
        return page(from: visible, limit: limit, rawCount: rows.count)
    }

    /// Accepted appreciations received by a user, same visibility rules.
    static func receivedBy(
        userId: UUID,
        viewerId: UUID?,
        limit: Int = listPageSize,
        before: Date? = nil
    ) async throws -> GratitudePage {
        var query = supabase.from("gratitudes")
            .select(feedSelect)
            .eq("recipient_id", value: userId)
            .eq("status", value: "accepted")
            .or(visibilityOrFilter(viewerId: viewerId))
        if let before {
            query = query.lt("accepted_at", value: before.ISO8601Format())
        }
        let rows: [Gratitude] = try await query
            .order("accepted_at", ascending: false)
            .limit(limit + 1)
            .execute().value
        let visible = rows.filter { $0.isVisible(to: viewerId) }
        return page(from: visible, limit: limit, rawCount: rows.count)
    }

    /// Single post (for notification taps).
    static func gratitude(id: UUID) async throws -> Gratitude {
        try await supabase.from("gratitudes")
            .select(rippleSelect)
            .eq("id", value: id)
            .single()
            .execute().value
    }

    /// Public post by SEO slug (`/for/{slug}`).
    static func gratitude(slug: String) async throws -> Gratitude {
        try await supabase.from("gratitudes")
            .select(feedSelect)
            .eq("slug", value: slug)
            .single()
            .execute().value
    }

    /// Pending appreciation opened via Universal Link claim token.
    static func gratitude(claimToken: UUID) async throws -> Gratitude {
        try await supabase.from("gratitudes")
            .select(feedSelect)
            .eq("claim_token", value: claimToken)
            .single()
            .execute().value
    }

    /// Public claim teaser for signed-out guests (no Supabase session required).
    struct ClaimPreview: Decodable, Sendable {
        let id: UUID
        let authorId: UUID
        let status: String
        let visibility: String?
        let message: String
        let mediaUrl: String?
        let mediaType: String?
        let previewOnly: Bool?
        let createdAt: Date?
        let slug: String?
        let recipientName: String?
        let author: AuthorPreview?

        struct AuthorPreview: Decodable, Sendable {
            let fullName: String?
            let avatarUrl: String?
            let username: String?
            enum CodingKeys: String, CodingKey {
                case fullName = "full_name"
                case avatarUrl = "avatar_url"
                case username
            }
        }

        enum CodingKeys: String, CodingKey {
            case id
            case authorId = "author_id"
            case status, visibility, message, slug
            case mediaUrl = "media_url"
            case mediaType = "media_type"
            case previewOnly = "preview_only"
            case createdAt = "created_at"
            case recipientName = "recipient_name"
            case author
        }

        /// Enough shape to render the claim review card before sign-in.
        func asGuestGratitude(claimToken: UUID) -> Gratitude {
            let authorProfile: Profile? = {
                guard let author else { return nil }
                return Profile(
                    id: authorId,
                    fullName: author.fullName,
                    headline: nil,
                    avatarUrl: author.avatarUrl,
                    email: nil,
                    username: author.username ?? "",
                    phone: nil,
                    favoriteNonprofitEin: nil,
                    favoriteNonprofitName: nil,
                    favoriteNonprofitWebsite: nil,
                    favoriteNonprofitHeadline: nil
                )
            }()
            return Gratitude(
                id: id,
                authorId: authorId,
                recipientId: nil,
                message: message,
                mediaUrl: mediaUrl,
                mediaType: mediaType,
                createdAt: createdAt,
                acceptedAt: nil,
                status: GratitudeStatus(rawValue: status) ?? .pending,
                visibility: visibility.flatMap(GratitudeVisibility.init(rawValue:)) ?? .public,
                acceptedAsPrivate: nil,
                recipientEmail: nil,
                recipientPhone: nil,
                recipientName: recipientName,
                slug: slug,
                claimToken: claimToken,
                inspiredByGratitudeId: nil,
                recipientEmailStatus: nil,
                recipientEmailError: nil,
                author: authorProfile,
                recipient: nil,
                hearts: nil,
                inspiredByParent: nil
            )
        }
    }

    static func claimPreview(token: UUID) async throws -> ClaimPreview {
        let url = AppConfig.webAppURL
            .appending(path: "api/claim")
            .appending(path: token.uuidString.lowercased())
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw URLError(.resourceUnavailable)
        }
        let decoder = JSONDecoder()
        // created_at may be ISO8601 with or without fractional seconds.
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            let frac = ISO8601DateFormatter()
            frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = frac.date(from: raw) { return date }
            let plain = ISO8601DateFormatter()
            plain.formatOptions = [.withInternetDateTime]
            if let date = plain.date(from: raw) { return date }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid date: \(raw)"
            )
        }
        return try decoder.decode(ClaimPreview.self, from: data)
    }

    /// Associates the signed-in user as recipient when they open a claim link
    /// (or first see a pending appreciation matched by email/phone).
    /// Notifies them with `gratitude_pending` from the author (deduped).
    ///
    /// Claims through `claim_gratitude_by_token`. The function sets
    /// `recipient_id` from `auth.uid()` and returns that row, or JSON null
    /// when this user cannot claim the token. The payload has no embeds.
    static func assignClaimRecipient(
        gratitudeId: UUID,
        claimToken: UUID,
        recipientId: UUID,
        authorId: UUID
    ) async throws {
        struct ClaimedRow: Decodable { let id: UUID }

        let claimed: ClaimedRow? = try await supabase
            .rpc("claim_gratitude_by_token", params: ["p_token": claimToken.uuidString])
            .execute()
            .value

        guard claimed != nil else { return }

        await insertNotification(
            userId: recipientId,
            type: "gratitude_pending",
            gratitudeId: gratitudeId,
            fromUserId: authorId
        )
    }

    /// When a pending appreciation shows up for the signed-in user (email/phone
    /// match or already linked), attach `recipient_id` if needed and ensure the
    /// in-app `gratitude_pending` notification exists — so Notifications is not
    /// empty until they accept or decline.
    static func ensurePendingRecipientLinked(_ gratitude: Gratitude, userId: UUID) async {
        guard gratitude.status == .pending || gratitude.status == nil else { return }
        guard gratitude.authorId != userId else { return }

        if gratitude.recipientId != userId, let token = gratitude.claimToken {
            try? await assignClaimRecipient(
                gratitudeId: gratitude.id,
                claimToken: token,
                recipientId: userId,
                authorId: gratitude.authorId
            )
            return
        }

        if gratitude.recipientId == userId || gratitude.recipientId == nil {
            await insertNotification(
                userId: userId,
                type: "gratitude_pending",
                gratitudeId: gratitude.id,
                fromUserId: gratitude.authorId
            )
        }
    }

    /// Accept or decline a pending appreciation (direct `gratitudes` update).
    /// Pass `visibility: "private"` only when the recipient accepts a public
    /// appreciation privately. Leave it nil for a plain accept so the key is
    /// omitted — a null would try to clear the sender's choice.
    static func respondToClaim(
        gratitudeId: UUID,
        recipientId: UUID,
        accept: Bool,
        visibility: String? = nil
    ) async throws -> Gratitude {
        struct ClaimUpdate: Encodable {
            let status: String
            let recipientId: String
            let acceptedAt: String?
            /// Set only for "accept privately" on a public appreciation.
            /// Leave nil for a normal accept so the sender's choice is kept.
            var visibility: String? = nil

            enum CodingKeys: String, CodingKey {
                case status
                case recipientId = "recipient_id"
                case acceptedAt = "accepted_at"
                case visibility
            }

            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(status, forKey: .status)
                try c.encode(recipientId, forKey: .recipientId)
                try c.encodeIfPresent(acceptedAt, forKey: .acceptedAt)
                // encodeIfPresent — a null visibility would try to clear the column.
                try c.encodeIfPresent(visibility, forKey: .visibility)
            }
        }

        // Never send "public", and never send visibility on a decline.
        let requestedVisibility = (accept && visibility == "private") ? "private" : nil
        let update = ClaimUpdate(
            status: accept ? "accepted" : "rejected",
            recipientId: recipientId.uuidString,
            acceptedAt: accept ? ISO8601DateFormatter().string(from: Date()) : nil,
            visibility: requestedVisibility
        )

        do {
            let updated: Gratitude = try await supabase.from("gratitudes")
                .update(update)
                .eq("id", value: gratitudeId)
                .eq("status", value: "pending")
                .select(feedSelect)
                .single()
                .execute().value

            // Clear the recipient's pending inbox row so the bell badge drops now.
            await markPendingNotificationsRead(gratitudeId: gratitudeId, userId: recipientId)

            if accept {
                await MainActor.run {
                    PermissionPromptScheduler.shared.noteAcceptedThisSession()
                    NotificationCenter.default.post(name: .gratitudeAccepted, object: updated)
                    NotificationCenter.default.post(name: .notificationsShouldRefresh, object: nil)
                }
                // Don't hold the accept UI on notification insert.
                Task {
                    await insertNotification(
                        userId: updated.authorId,
                        type: "gratitude_received",
                        gratitudeId: updated.id,
                        fromUserId: recipientId
                    )
                }
            } else {
                await MainActor.run {
                    NotificationCenter.default.post(name: .notificationsShouldRefresh, object: nil)
                }
            }

            return updated
        } catch {
            // Concurrent accept/decline already landed — return the current row.
            let current = try await gratitude(id: gratitudeId)
            if accept, current.status == .accepted {
                await markPendingNotificationsRead(gratitudeId: gratitudeId, userId: recipientId)
                await MainActor.run {
                    PermissionPromptScheduler.shared.noteAcceptedThisSession()
                    NotificationCenter.default.post(name: .gratitudeAccepted, object: current)
                    NotificationCenter.default.post(name: .notificationsShouldRefresh, object: nil)
                }
                return current
            }
            if !accept, current.status == .rejected {
                await markPendingNotificationsRead(gratitudeId: gratitudeId, userId: recipientId)
                await MainActor.run {
                    NotificationCenter.default.post(name: .notificationsShouldRefresh, object: nil)
                }
                return current
            }
            throw error
        }
    }

    /// Hearts on posts this user sent or received — people they inspired.
    /// Excludes the profile owner hearting their own posts. Visibility of the
    /// underlying post is enforced for the viewer.
    static func inspirations(userId: UUID, viewerId: UUID?, limit: Int = 100) async throws -> [Inspiration] {
        let all: [Inspiration] = try await supabase.from("hearts")
            .select("""
            id, created_at,
            user:profiles!hearts_user_id_fkey(*),
            gratitude:gratitudes!hearts_gratitude_id_fkey!inner(
                *,
                author:profiles!gratitudes_author_id_fkey(*),
                recipient:profiles!gratitudes_recipient_id_fkey(*),
                hearts(count)
            )
            """)
            .or("author_id.eq.\(userId.uuidString),recipient_id.eq.\(userId.uuidString)",
                referencedTable: "gratitudes")
            .eq("gratitude.status", value: "accepted")
            .neq("user_id", value: userId)
            .order("created_at", ascending: false)
            .limit(limit)
            .execute().value
        return all
            .filter { $0.gratitude?.isVisible(to: viewerId) ?? false }
            .reduce(into: [Inspiration]()) { unique, next in
                // One row per person (newest heart first).
                guard let personId = next.user?.id else {
                    unique.append(next)
                    return
                }
                if !unique.contains(where: { $0.user?.id == personId }) {
                    unique.append(next)
                }
            }
    }

    /// Accepted thanks inspired by an appreciation involving this profile
    /// (parent author or recipient), authored by someone else to someone else.
    /// Powers the Ripple Effect tab “Ripples” list — excludes posts where this
    /// profile is the giver or receiver of the child appreciation.
    static func ripples(userId: UUID, viewerId: UUID?, limit: Int = 100) async throws -> [Gratitude] {
        // 1) Parent posts this profile sent or received (ids only).
        struct IdRow: Decodable { let id: UUID }
        let parentRows: [IdRow] = try await supabase.from("gratitudes")
            .select("id")
            .or("author_id.eq.\(userId.uuidString),recipient_id.eq.\(userId.uuidString)")
            .eq("status", value: "accepted")
            .limit(500)
            .execute().value
        let parentIds = parentRows.map(\.id)
        guard !parentIds.isEmpty else { return [] }

        // 2) Children that cite those parents — others thanking others.
        let all: [Gratitude] = try await supabase.from("gratitudes")
            .select(rippleSelect)
            .in("inspired_by_gratitude_id", values: parentIds.map { $0.uuidString.lowercased() })
            .neq("author_id", value: userId)
            .eq("status", value: "accepted")
            .order("created_at", ascending: false)
            .limit(limit * 2) // room after excluding self as recipient
            .execute().value

        return all
            .filter { child in
                guard child.authorId != userId else { return false }
                if child.recipientId == userId { return false }
                guard child.isVisible(to: viewerId) else { return false }
                guard let parent = child.inspiredByParent else { return false }
                return parent.isVisible(to: viewerId)
            }
            .prefix(limit)
            .map { $0 }
    }

    // MARK: Compose

    /// Creates a pending appreciation via the web create API so claim email
    /// resolution matches production (profiles.email → auth.users).
    /// One automatic retry, and only when the failure is a dropped connection.
    static func create(_ new: NewGratitude) async throws -> Gratitude {
        var payload = new
        await resolveRecipientContact(&payload)

        // Leave inspired_by unset unless the client already chose a parent
        // (pay-it-forward / ripple). The create API fills the 7-day fallback —
        // doing that lookup here doubled Continue latency for no gain.

        let startedAt = Date()
        do {
            return try await performCreate(payload, startedAt: startedAt)
        } catch let failure as AppreciationSendFailure {
            throw failure
        } catch {
            guard isRetryableNetworkError(error) else {
                throw AppreciationSendFailure.wrapping(error, stage: "create", attemptNumber: 1)
            }
        }

        // The first request may have inserted before the connection dropped.
        // Reuse that row instead of posting a second appreciation.
        if let existing = await recentCreatedMatch(for: payload, around: startedAt) {
            return existing
        }

        do {
            return try await performCreate(payload, startedAt: startedAt)
        } catch let failure as AppreciationSendFailure {
            throw AppreciationSendFailure(
                message: failure.message,
                stage: failure.stage,
                attemptNumber: max(failure.attemptNumber, 2),
                httpStatus: failure.httpStatus,
                underlying: failure.underlying
            )
        } catch {
            if isRetryableNetworkError(error),
               let existing = await recentCreatedMatch(for: payload, around: startedAt) {
                return existing
            }
            throw AppreciationSendFailure.wrapping(error, stage: "create", attemptNumber: 2)
        }
    }

    private static func performCreate(_ payload: NewGratitude, startedAt: Date) async throws -> Gratitude {
        guard let session = try? await supabase.auth.session else {
            throw URLError(.userAuthenticationRequired)
        }

        struct CreateBody: Encodable {
            let recipient_id: String?
            let recipient_email: String?
            let recipient_phone: String?
            let recipient_name: String?
            let message: String
            let media_url: String?
            let media_type: String?
            let visibility: String
            let source: String
            let inspired_by_gratitude_id: String?
        }

        var request = URLRequest(
            url: AppConfig.webAppURL.appending(path: "api/gratitudes")
        )
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        // Stable for this payload so retries after a timeout don't create duplicates.
        let idempotencySeed = [
            payload.authorId.uuidString,
            payload.message,
            payload.recipientId?.uuidString ?? "",
            payload.recipientEmail ?? "",
            payload.recipientPhone ?? "",
            payload.recipientName ?? "",
            payload.mediaUrl ?? "",
            payload.visibility,
            payload.inspiredByGratitudeId?.uuidString ?? "",
        ].joined(separator: "|")
        request.setValue(idempotencyKey(from: idempotencySeed), forHTTPHeaderField: "X-Idempotency-Key")
        // Create returns after DB insert; claim email is sent asynchronously on the server.
        request.timeoutInterval = 45
        request.httpBody = try JSONEncoder().encode(
            CreateBody(
                recipient_id: payload.recipientId?.uuidString.lowercased(),
                recipient_email: payload.recipientEmail,
                recipient_phone: payload.recipientPhone,
                recipient_name: payload.recipientName,
                message: payload.message,
                media_url: payload.mediaUrl,
                media_type: payload.mediaType,
                visibility: payload.visibility,
                source: payload.source,
                inspired_by_gratitude_id: payload.inspiredByGratitudeId?.uuidString.lowercased()
            )
        )

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200..<300).contains(http.statusCode) else {
            struct APIError: Decodable { let error: String? }
            let message = (try? JSONDecoder().decode(APIError.self, from: data))?.error
            throw NSError(
                domain: "OpenThanks",
                code: http.statusCode,
                userInfo: [
                    NSLocalizedDescriptionKey: message ?? "Couldn't create the appreciation."
                ]
            )
        }

        var created = try await createdGratitude(
            from: data,
            httpStatus: http.statusCode,
            fallback: payload,
            startedAt: startedAt
        )

        // Fallback if an older API build didn't persist inspired_by on insert.
        if created.inspiredByGratitudeId == nil, let parentId = payload.inspiredByGratitudeId {
            struct InspiredByUpdate: Encodable {
                let inspired_by_gratitude_id: String
            }
            _ = try? await supabase.from("gratitudes")
                .update(InspiredByUpdate(inspired_by_gratitude_id: parentId.uuidString.lowercased()))
                .eq("id", value: created.id)
                .eq("author_id", value: payload.authorId)
                .execute()
            created.inspiredByGratitudeId = parentId
        }

        // Re-fetch with feed embeds (author/recipient) for the success UI.
        if let hydrated = await fetchGratitudeIfPresent(id: created.id) {
            return hydrated
        }
        return created
    }

    /// A 2xx create is a successful insert even when the JSON shape or dates
    /// don't match `Gratitude`. Prefer a typed decode, then the row id, then
    /// the author's matching note from this attempt.
    private static func createdGratitude(
        from data: Data,
        httpStatus: Int,
        fallback: NewGratitude,
        startedAt: Date
    ) async throws -> Gratitude {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom(decodeFlexibleDate)

        struct CreateEnvelope: Decodable { let gratitude: Gratitude? }
        if let envelope = try? decoder.decode(CreateEnvelope.self, from: data),
           let gratitude = envelope.gratitude {
            return gratitude
        }
        if let direct = try? decoder.decode(Gratitude.self, from: data) {
            return direct
        }
        if let object = gratitudeDictionary(from: data),
           let id = uuid(from: object["id"]) {
            if let hydrated = await fetchGratitudeIfPresent(id: id) {
                return hydrated
            }
            return gratitude(fromLoose: object, id: id, fallback: fallback)
        }
        if let matched = await recentCreatedMatch(for: fallback, around: startedAt) {
            return matched
        }

        throw AppreciationSendFailure(
            message: "Couldn't confirm the send. Your draft is still here.",
            stage: "decode",
            attemptNumber: 1,
            httpStatus: httpStatus,
            underlying: NSError(
                domain: NSCocoaErrorDomain,
                code: 4864,
                userInfo: [
                    NSLocalizedDescriptionKey: "The data couldn’t be read because it isn’t in the correct format."
                ]
            )
        )
    }

    private static func fetchGratitudeIfPresent(id: UUID) async -> Gratitude? {
        let row: Gratitude? = try? await supabase.from("gratitudes")
            .select(feedSelect)
            .eq("id", value: id)
            .single()
            .execute()
            .value
        return row
    }

    /// Same message from this author, written during this send attempt.
    /// The window only covers clock skew before `startedAt`; newer rows still match.
    private static func recentCreatedMatch(for payload: NewGratitude, around startedAt: Date) async -> Gratitude? {
        let since = startedAt.addingTimeInterval(-15)
        let rows: [Gratitude] = (try? await supabase.from("gratitudes")
            .select(feedSelect)
            .eq("author_id", value: payload.authorId.uuidString.lowercased())
            .eq("message", value: payload.message)
            .gte("created_at", value: since.ISO8601Format())
            .order("created_at", ascending: false)
            .limit(5)
            .execute()
            .value) ?? []
        return rows.first { recipientMatches($0, payload: payload) }
    }

    private static func recipientMatches(_ row: Gratitude, payload: NewGratitude) -> Bool {
        if let wantedId = payload.recipientId, let rowId = row.recipientId, rowId != wantedId {
            return false
        }
        if let wantedEmail = normalizedContact(payload.recipientEmail),
           let rowEmail = normalizedContact(row.recipientEmail),
           wantedEmail != rowEmail {
            return false
        }
        if let wantedPhone = normalizedContact(payload.recipientPhone),
           let rowPhone = normalizedContact(row.recipientPhone),
           wantedPhone != rowPhone {
            return false
        }
        // Name-only sends have no stronger identity. Don't reject a member
        // match just because the API stored a longer profile name.
        let hasStrongIdentity = payload.recipientId != nil
            || normalizedContact(payload.recipientEmail) != nil
            || normalizedContact(payload.recipientPhone) != nil
        if !hasStrongIdentity,
           let wantedName = normalizedContact(payload.recipientName),
           let rowName = normalizedContact(row.recipientName),
           wantedName != rowName {
            return false
        }
        return true
    }

    private static func normalizedContact(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed.lowercased()
    }

    private static func gratitudeDictionary(from data: Data) -> [String: Any]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return gratitudeDictionary(json, depth: 0)
    }

    private static func gratitudeDictionary(_ json: Any, depth: Int) -> [String: Any]? {
        guard depth < 5 else { return nil }
        if let array = json as? [Any] {
            for item in array {
                if let found = gratitudeDictionary(item, depth: depth + 1) { return found }
            }
            return nil
        }
        guard let dict = json as? [String: Any] else { return nil }
        if let nested = dict["gratitude"],
           let found = gratitudeDictionary(nested, depth: depth + 1) {
            return found
        }
        if let nested = dict["data"],
           let found = gratitudeDictionary(nested, depth: depth + 1) {
            return found
        }
        if uuid(from: dict["id"]) != nil { return dict }
        return nil
    }

    private static func gratitude(
        fromLoose object: [String: Any],
        id: UUID,
        fallback: NewGratitude
    ) -> Gratitude {
        let authorId = uuid(from: object["author_id"]) ?? fallback.authorId
        let message = (object["message"] as? String).flatMap { value in
            value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        } ?? fallback.message
        let visibilityRaw = (object["visibility"] as? String) ?? fallback.visibility
        return Gratitude(
            id: id,
            authorId: authorId,
            recipientId: uuid(from: object["recipient_id"]) ?? fallback.recipientId,
            message: message,
            mediaUrl: string(object["media_url"]) ?? fallback.mediaUrl,
            mediaType: string(object["media_type"]) ?? fallback.mediaType,
            createdAt: date(from: object["created_at"]) ?? Date(),
            acceptedAt: date(from: object["accepted_at"]),
            status: string(object["status"]).flatMap(GratitudeStatus.init(rawValue:)) ?? .pending,
            visibility: GratitudeVisibility(rawValue: visibilityRaw),
            acceptedAsPrivate: object["accepted_as_private"] as? Bool,
            recipientEmail: string(object["recipient_email"]) ?? fallback.recipientEmail,
            recipientPhone: string(object["recipient_phone"]) ?? fallback.recipientPhone,
            recipientName: string(object["recipient_name"]) ?? fallback.recipientName,
            slug: string(object["slug"]),
            claimToken: uuid(from: object["claim_token"]),
            inspiredByGratitudeId: uuid(from: object["inspired_by_gratitude_id"]) ?? fallback.inspiredByGratitudeId,
            recipientEmailStatus: string(object["recipient_email_status"]),
            recipientEmailError: string(object["recipient_email_error"]),
            author: nil,
            recipient: nil,
            hearts: nil,
            inspiredByParent: nil
        )
    }

    private static func uuid(from value: Any?) -> UUID? {
        if let uuid = value as? UUID { return uuid }
        if let string = value as? String { return UUID(uuidString: string) }
        return nil
    }

    private static func string(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func date(from value: Any?) -> Date? {
        guard let raw = value as? String else { return nil }
        return parseISO8601(raw)
    }

    private static let fractionalISO8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let internetISO8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static func parseISO8601(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let date = fractionalISO8601.date(from: trimmed) { return date }
        if let date = internetISO8601.date(from: trimmed) { return date }
        guard let dot = trimmed.firstIndex(of: ".") else { return nil }
        let tail = trimmed[dot...]
        guard let zone = tail.firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) else {
            return nil
        }
        let stripped = String(trimmed[..<dot]) + String(trimmed[zone...])
        return internetISO8601.date(from: stripped)
    }

    @Sendable
    private static func decodeFlexibleDate(_ decoder: Decoder) throws -> Date {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        if let date = parseISO8601(raw) { return date }
        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "Unrecognized date \(raw)"
        )
    }

    /// Runs `operation` a second time only when the first failure is a network drop.
    /// HTTP responses and decode failures are returned as-is.
    private static func withNetworkRetry<T>(
        stage: String,
        _ operation: () async throws -> T
    ) async throws -> T {
        do {
            return try await operation()
        } catch let failure as AppreciationSendFailure {
            throw failure
        } catch {
            guard isRetryableNetworkError(error) else {
                throw AppreciationSendFailure.wrapping(error, stage: stage, attemptNumber: 1)
            }
        }

        do {
            return try await operation()
        } catch let failure as AppreciationSendFailure {
            throw AppreciationSendFailure(
                message: failure.message,
                stage: failure.stage,
                attemptNumber: max(failure.attemptNumber, 2),
                httpStatus: failure.httpStatus,
                underlying: failure.underlying
            )
        } catch {
            throw AppreciationSendFailure.wrapping(error, stage: stage, attemptNumber: 2)
        }
    }

    /// Contact fields for a member — used when thanking from their profile.
    struct ProfileContact: Decodable {
        let id: UUID
        let email: String?
        let phone: String?
        let fullName: String?

        enum CodingKeys: String, CodingKey {
            case id, email, phone
            case fullName = "full_name"
        }
    }

    static func profileContact(id: UUID) async throws -> ProfileContact {
        try await supabase.from("profiles")
            .select("id, email, phone, full_name")
            .eq("id", value: id)
            .single()
            .execute().value
    }

    /// Fills recipient_id / email / name from profiles when thanking a member
    /// (e.g. from their profile) or when only an email/phone was typed.
    /// Never copies the member's account phone onto the gratitude — that number
    /// is private unless the sender typed it themselves.
    private static func resolveRecipientContact(_ payload: inout NewGratitude) async {
        if let recipientId = payload.recipientId {
            if let row = try? await profileContact(id: recipientId) {
                if isBlank(payload.recipientEmail),
                   let email = row.email?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !email.isEmpty {
                    payload.recipientEmail = AuthService.normalizedEmail(email)
                }
                if isBlank(payload.recipientName),
                   let name = row.fullName?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !name.isEmpty {
                    payload.recipientName = name
                }
            }
        }

        if payload.recipientId == nil {
            payload.recipientId = await matchingProfileId(
                email: payload.recipientEmail,
                phone: payload.recipientPhone
            )
        }
    }

    /// Profile id when the typed email or phone already belongs to a member.
    static func matchingProfileId(email: String?, phone: String?) async -> UUID? {
        struct IdRow: Decodable { let id: UUID }
        if let email = email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !email.isEmpty,
           let row: IdRow = try? await supabase.from("profiles")
            .select("id")
            .eq("email", value: email)
            .single()
            .execute().value {
            return row.id
        }
        if let phone = phone?.trimmingCharacters(in: .whitespacesAndNewlines),
           !phone.isEmpty,
           let row: IdRow = try? await supabase.from("profiles")
            .select("id")
            .eq("phone", value: phone)
            .single()
            .execute().value {
            return row.id
        }
        return nil
    }

    private static func isBlank(_ value: String?) -> Bool {
        value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
    }

    /// Claim email + in-app notice for a pending row that was saved before it had
    /// a recipient (Watch drafts). Same delivery the create API does on first save.
    static func deliverPendingAppreciation(_ gratitude: Gratitude, authorId: UUID) async {
        if let recipientId = gratitude.recipientId, recipientId != authorId {
            await insertNotification(
                userId: recipientId,
                type: "gratitude_pending",
                gratitudeId: gratitude.id,
                fromUserId: authorId
            )
        }
        let email = gratitude.recipientEmail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if gratitude.recipientId != nil || !email.isEmpty {
            try? await sendEmailReminder(gratitudeId: gratitude.id)
        }
    }

    /// Update a pending appreciation you authored.
    /// A 2xx body that doesn't match `Gratitude` still counts — the row is re-read.
    static func update(id: UUID, update: GratitudeUpdate) async throws -> Gratitude {
        try await withNetworkRetry(stage: "update") {
            do {
                let updated: Gratitude = try await supabase.from("gratitudes")
                    .update(update)
                    .eq("id", value: id)
                    .select(feedSelect)
                    .single()
                    .execute().value
                return updated
            } catch {
                if isResponseDecodingError(error),
                   let row = await fetchGratitudeIfPresent(id: id) {
                    return row
                }
                throw error
            }
        }
    }


    private static func isResponseDecodingError(_ error: Error) -> Bool {
        if error is DecodingError { return true }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && (ns.code == 3840 || ns.code == 4864) { return true }
        let lower = ns.localizedDescription.lowercased()
        return lower.contains("correct format") || lower.contains("couldn't be read") || lower.contains("couldn’t be read")
    }

    /// Delete an appreciation you authored (typically still pending).
    static func delete(id: UUID) async throws {
        try await supabase.from("gratitudes")
            .delete()
            .eq("id", value: id)
            .execute()
    }

    /// Uploads a profile photo and returns its public URL.
    static func uploadAvatar(data: Data, contentType: String, userId: UUID) async throws -> URL {
        try await uploadToBucket(AppConfig.avatarBucket, data: data, contentType: contentType, userId: userId)
    }

    /// Uploads a post photo/video and returns its public URL.
    static func uploadMedia(data: Data, contentType: String, userId: UUID) async throws -> URL {
        try await withNetworkRetry(stage: "upload") {
            try await uploadToBucket(AppConfig.mediaBucket, data: data, contentType: contentType, userId: userId)
        }
    }

    private static func uploadToBucket(
        _ bucket: String,
        data: Data,
        contentType: String,
        userId: UUID
    ) async throws -> URL {
        let ext = Self.fileExtension(for: contentType)
        let path = "\(userId.uuidString.lowercased())/\(UUID().uuidString.lowercased()).\(ext)"
        try await supabase.storage
            .from(bucket)
            .upload(path, data: data, options: .init(contentType: contentType, upsert: true))
        return try supabase.storage.from(bucket).getPublicURL(path: path)
    }

    private static func fileExtension(for contentType: String) -> String {
        let lower = contentType.lowercased()
        if lower.contains("png") { return "png" }
        if lower.contains("webp") { return "webp" }
        if lower.contains("mp4") { return "mp4" }
        if lower.contains("webm") { return "webm" }
        if lower.contains("quicktime") || lower.contains("mov") { return "mov" }
        if lower.contains("jpeg") || lower.contains("jpg") { return "jpg" }
        return "bin"
    }

    // MARK: Hearts

    /// Returns the set of gratitude IDs the user has hearted, among `ids`.
    static func myHearts(userId: UUID, among ids: [UUID]) async throws -> Set<UUID> {
        guard !ids.isEmpty else { return [] }
        struct Row: Decodable { let gratitude_id: UUID }
        let rows: [Row] = try await supabase.from("hearts")
            .select("gratitude_id")
            .eq("user_id", value: userId)
            .in("gratitude_id", values: ids.map(\.uuidString))
            .execute().value
        return Set(rows.map(\.gratitude_id))
    }

    /// In-process dedupe so feed scroll + detail open don't spam the RPC.
    private actor RecordedViewDedupe {
        var ids = Set<UUID>()
        func claim(_ id: UUID) -> Bool {
            if ids.contains(id) { return false }
            ids.insert(id)
            return true
        }
        func release(_ id: UUID) { ids.remove(id) }
    }

    private static let recordedViews = RecordedViewDedupe()

    /// Record that the signed-in user saw an appreciation (detail or feed).
    /// Authors viewing their own note are skipped (RPC + local guard). Safe to retry.
    static func recordView(gratitudeId: UUID, userId: UUID, authorId: UUID) async {
        guard userId != authorId else { return }
        guard await recordedViews.claim(gratitudeId) else { return }
        do {
            try await supabase
                .rpc("record_appreciation_view", params: ["p_gratitude_id": gratitudeId.uuidString])
                .execute()
        } catch {
            // Allow a later retry (feed → detail) if this attempt failed.
            await recordedViews.release(gratitudeId)
            #if DEBUG
            if !error.isCancellation {
                print("[views] record failed for \(gratitudeId.uuidString): \(error.localizedDescription)")
            }
            #endif
        }
    }

    /// Lightweight eye-count for feed cards — no profile fetches.
    static func viewCount(
        for gratitudeId: UUID,
        excluding viewerId: UUID? = nil
    ) async throws -> Int {
        var query = supabase.from("appreciation_views")
            .select("id", head: true, count: .exact)
            .eq("gratitude_id", value: gratitudeId)
        if let viewerId {
            query = query.neq("user_id", value: viewerId.uuidString)
        }
        return try await query.execute().count ?? 0
    }

    /// People who viewed an appreciation (author/recipient only via RLS),
    /// most recent first. Excludes the current viewer from the returned list.
    static func viewers(
        for gratitudeId: UUID,
        excluding viewerId: UUID? = nil,
        limit: Int = 50
    ) async throws -> (count: Int, viewers: [Profile]) {
        struct ViewRow: Decodable {
            let userId: UUID
            enum CodingKeys: String, CodingKey { case userId = "user_id" }
        }

        let rows: [ViewRow] = try await supabase.from("appreciation_views")
            .select("user_id, last_viewed_at")
            .eq("gratitude_id", value: gratitudeId)
            .order("last_viewed_at", ascending: false)
            .execute().value

        var userIds = rows.map(\.userId)
        if let viewerId {
            userIds.removeAll { $0 == viewerId }
        }
        let count = userIds.count
        guard count > 0 else { return (0, []) }

        let previewIds = Array(userIds.prefix(limit))
        let profiles: [Profile] = try await supabase.from("profiles")
            .select("id, username, full_name, avatar_url, headline")
            .in("id", values: previewIds.map(\.uuidString))
            .execute().value

        let byId = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })
        let ordered = previewIds.compactMap { byId[$0] }
        return (count, ordered)
    }

    /// People who hearted an appreciation, most recent first.
    /// `hearts.user_id` points at auth.users, so profiles are fetched in a
    /// second query (same approach as the web `/api/hearts` endpoint).
    /// `userIds` is the full ordered list (for stale-unheart count correction).
    static func hearters(
        for gratitudeId: UUID,
        limit: Int = 50
    ) async throws -> (count: Int, hearters: [Profile], userIds: [UUID]) {
        struct HeartRow: Decodable {
            let userId: UUID
            enum CodingKeys: String, CodingKey { case userId = "user_id" }
        }

        let rows: [HeartRow] = try await supabase.from("hearts")
            .select("user_id, created_at")
            .eq("gratitude_id", value: gratitudeId)
            .order("created_at", ascending: false)
            .execute().value

        let userIds = rows.map(\.userId)
        let count = userIds.count
        guard count > 0 else { return (0, [], []) }

        let previewIds = Array(userIds.prefix(limit))
        let profiles: [Profile] = try await supabase.from("profiles")
            .select("id, username, full_name, avatar_url, headline")
            .in("id", values: previewIds.map(\.uuidString))
            .execute().value

        let byId = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })
        let ordered = previewIds.compactMap { byId[$0] }
        return (count, ordered, userIds)
    }

    static func heart(
        gratitudeId: UUID,
        userId: UUID,
        authorId: UUID,
        recipientId: UUID? = nil
    ) async throws {
        do {
            try await supabase.from("hearts")
                .insert(["gratitude_id": gratitudeId.uuidString,
                         "user_id": userId.uuidString])
                .execute()
        } catch {
            // Unique (gratitude_id, user_id) — already hearted. Treat as success so
            // optimistic UI is not rolled back to an empty count.
            if isUniqueConstraintViolation(error) { return }
            throw error
        }

        // Notify author + recipient (skip the hearter). DB trigger also covers
        // this; client insert stays for environments before the migration lands.
        var notifyIds: [UUID] = []
        if authorId != userId { notifyIds.append(authorId) }
        if let recipientId, recipientId != userId, recipientId != authorId {
            notifyIds.append(recipientId)
        }
        for target in notifyIds {
            await insertNotification(
                userId: target,
                type: "heart_received",
                gratitudeId: gratitudeId,
                fromUserId: userId
            )
        }
    }

    private static func isUniqueConstraintViolation(_ error: Error) -> Bool {
        let text = error.localizedDescription.lowercased()
        return text.contains("23505")
            || text.contains("duplicate")
            || text.contains("unique")
    }

    static func unheart(gratitudeId: UUID, userId: UUID) async throws {
        try await supabase.from("hearts")
            .delete()
            .eq("gratitude_id", value: gratitudeId)
            .eq("user_id", value: userId)
            .execute()
    }

    // MARK: Notifications

    /// Best-effort insert — never fails the calling action.
    /// Dedupes `gratitude_pending` / `gratitude_received` (same recipient + post)
    /// and `heart_received` (same hearter + post) so repeats don't spam the inbox.
    private static func insertNotification(
        userId: UUID,
        type: String,
        gratitudeId: UUID,
        fromUserId: UUID
    ) async {
        if type == "gratitude_pending"
            || type == "gratitude_received"
            || type == "heart_received"
        {
            struct IdRow: Decodable { let id: UUID }
            var query = supabase.from("notifications")
                .select("id")
                .eq("user_id", value: userId)
                .eq("gratitude_id", value: gratitudeId)
                .eq("type", value: type)
            if type == "heart_received" {
                query = query.eq("from_user_id", value: fromUserId)
            }
            let existing: [IdRow] = (try? await query
                .limit(1)
                .execute().value) ?? []
            if !existing.isEmpty { return }
        }

        _ = try? await supabase.from("notifications").insert([
            "user_id": userId.uuidString,
            "type": type,
            "gratitude_id": gratitudeId.uuidString,
            "from_user_id": fromUserId.uuidString,
        ]).execute()
    }

    static func notifications(userId: UUID, limit: Int = 50) async throws -> [AppNotification] {
        await expireStaleFridayNotifications(userId: userId)
        let notes: [AppNotification] = try await supabase.from("notifications")
            .select("*, from_user:profiles!notifications_from_user_id_fkey(*)")
            .eq("user_id", value: userId)
            .or(Self.activeNotificationsOrFilter)
            .order("created_at", ascending: false)
            .limit(limit)
            .execute().value
        return notes
    }

    /// Badge count only — avoids loading notification rows + profile embeds.
    static func unreadNotificationCount(userId: UUID) async throws -> Int {
        try await supabase.from("notifications")
            .select("id", head: true, count: .exact)
            .eq("user_id", value: userId)
            .eq("read", value: false)
            .or(Self.activeNotificationsOrFilter)
            .execute().count ?? 0
    }

    /// Weekly Friday prompts older than this leave the inbox.
    static let fridayNotificationMaxAgeDays = 21

    /// PostgREST `or`: keep non-Friday rows, or Friday rows within the retention window.
    private static var activeNotificationsOrFilter: String {
        // Quote the timestamp — unquoted ISO8601 colons break PostgREST parsing.
        "type.neq.gratitude_friday,created_at.gte.\"\(fridayNotificationCutoffISO8601)\""
    }

    private static var fridayNotificationCutoffISO8601: String {
        let cutoff = Calendar.current.date(
            byAdding: .day,
            value: -fridayNotificationMaxAgeDays,
            to: Date()
        ) ?? Date().addingTimeInterval(-TimeInterval(fridayNotificationMaxAgeDays * 86_400))
        return ISO8601DateFormatter().string(from: cutoff)
    }

    /// Deletes this user's Friday prompts older than three weeks (don't wait for cron).
    private static func expireStaleFridayNotifications(userId: UUID) async {
        _ = try? await supabase.from("notifications")
            .delete()
            .eq("user_id", value: userId)
            .eq("type", value: "gratitude_friday")
            .lt("created_at", value: fridayNotificationCutoffISO8601)
            .execute()
    }

    static func markRead(id: UUID) async throws {
        try await supabase.from("notifications")
            .update(["read": true])
            .eq("id", value: id)
            .execute()
    }

    static func markAllRead(userId: UUID) async throws {
        try await supabase.from("notifications")
            .update(["read": true])
            .eq("user_id", value: userId)
            .eq("read", value: false)
            .execute()
    }

    /// After accept / accept-privately / decline — clear unread `gratitude_pending`
    /// rows for this note so the Notifications badge updates immediately.
    static func markPendingNotificationsRead(gratitudeId: UUID, userId: UUID) async {
        _ = try? await supabase.from("notifications")
            .update(["read": true])
            .eq("user_id", value: userId)
            .eq("gratitude_id", value: gratitudeId)
            .eq("type", value: "gratitude_pending")
            .eq("read", value: false)
            .execute()
    }

    /// Accepted notes addressed to this user. Head count only — no row payloads.
    static func acceptedReceivedCount(recipientId: UUID) async throws -> Int {
        try await supabase.from("gratitudes")
            .select("id", head: true, count: .exact)
            .eq("recipient_id", value: recipientId)
            .eq("status", value: "accepted")
            .execute().count ?? 0
    }

    // MARK: Stats

    static func stats(userId: UUID) async throws -> ProfileStats {
        async let sent = supabase.from("gratitudes")
            .select("id", head: true, count: .exact)
            .eq("author_id", value: userId)
            .eq("status", value: "accepted")
            .execute().count
        async let received = supabase.from("gratitudes")
            .select("id", head: true, count: .exact)
            .eq("recipient_id", value: userId)
            .eq("status", value: "accepted")
            .execute().count
        // Distinct people who hearted an accepted post this user sent or received,
        // excluding the user hearting their own posts.
        struct HeartRow: Decodable { let user_id: UUID }
        async let inspiredRows: [HeartRow] = supabase.from("hearts")
            .select("user_id, gratitudes!inner(author_id, recipient_id, status)")
            .or("author_id.eq.\(userId.uuidString),recipient_id.eq.\(userId.uuidString)",
                referencedTable: "gratitudes")
            .eq("gratitudes.status", value: "accepted")
            .neq("user_id", value: userId)
            .execute().value

        let (sentCount, receivedCount, rows) = try await (sent, received, inspiredRows)

        // Ripples: accepted children inspired by a post this user sent or received.
        let rippleRows = (try? await ripples(userId: userId, viewerId: userId, limit: 200)) ?? []

        return ProfileStats(
            sent: sentCount ?? 0,
            received: receivedCount ?? 0,
            inspired: Set(rows.map(\.user_id)).count,
            ripplesPassedOn: rippleRows.count
        )
    }

    // MARK: Profile

    static func profile(id: UUID) async throws -> Profile {
        try await supabase.from("profiles")
            .select()
            .eq("id", value: id)
            .single()
            .execute().value
    }

    static func profile(username: String) async throws -> Profile {
        try await supabase.from("profiles")
            .select()
            .eq("username", value: username.lowercased())
            .single()
            .execute().value
    }

    /// Lookup by email (calendar attendee → OpenThanks member chip).
    static func profile(email: String) async throws -> Profile? {
        let normalized = email
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !normalized.isEmpty else { return nil }
        let rows: [Profile] = try await supabase.from("profiles")
            .select()
            .eq("email", value: normalized)
            .limit(1)
            .execute().value
        return rows.first
    }

    /// People search by name or username (same filters as the web home search).
    static func searchProfiles(query: String, limit: Int = 10) async throws -> [Profile] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }

        // Keep the PostgREST `or` filter valid and avoid wildcard injection.
        let safe = trimmed
            .replacingOccurrences(of: ",", with: " ")
            .replacingOccurrences(of: "(", with: "")
            .replacingOccurrences(of: ")", with: "")
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "%", with: "")
            .replacingOccurrences(of: "*", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard safe.count >= 2 else { return [] }

        let pattern = "%\(safe)%"
        return try await supabase.from("profiles")
            .select()
            .or("full_name.ilike.\"\(pattern)\",username.ilike.\"\(pattern)\"")
            .order("full_name", ascending: true)
            .limit(limit)
            .execute().value
    }

    /// Profile update. Pass `clearOptionalFields: true` from Edit Profile so
    /// clearing headline/nonprofit writes SQL NULL. Required onboarding patches
    /// name, username, avatar, and optional headline.
    struct ProfileUpdate: Encodable {
        var fullName: String?
        var username: String
        var avatarUrl: String?
        var headline: String?
        var favoriteNonprofitEin: String?
        var favoriteNonprofitName: String?
        var favoriteNonprofitWebsite: String?
        var favoriteNonprofitHeadline: String?
        var clearOptionalFields = false

        enum CodingKeys: String, CodingKey {
            case fullName = "full_name"
            case username
            case avatarUrl = "avatar_url"
            case headline
            case favoriteNonprofitEin = "favorite_nonprofit_ein"
            case favoriteNonprofitName = "favorite_nonprofit_name"
            case favoriteNonprofitWebsite = "favorite_nonprofit_website"
            case favoriteNonprofitHeadline = "favorite_nonprofit_headline"
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(fullName, forKey: .fullName)
            try c.encode(username, forKey: .username)
            try c.encodeIfPresent(avatarUrl, forKey: .avatarUrl)
            if clearOptionalFields {
                try c.encode(headline, forKey: .headline)
                try c.encode(favoriteNonprofitEin, forKey: .favoriteNonprofitEin)
                try c.encode(favoriteNonprofitName, forKey: .favoriteNonprofitName)
                try c.encode(favoriteNonprofitWebsite, forKey: .favoriteNonprofitWebsite)
                try c.encode(favoriteNonprofitHeadline, forKey: .favoriteNonprofitHeadline)
            } else {
                try c.encodeIfPresent(headline, forKey: .headline)
                try c.encodeIfPresent(favoriteNonprofitEin, forKey: .favoriteNonprofitEin)
                try c.encodeIfPresent(favoriteNonprofitName, forKey: .favoriteNonprofitName)
                try c.encodeIfPresent(favoriteNonprofitWebsite, forKey: .favoriteNonprofitWebsite)
                try c.encodeIfPresent(favoriteNonprofitHeadline, forKey: .favoriteNonprofitHeadline)
            }
        }
    }

    static func updateProfile(userId: UUID, update: ProfileUpdate) async throws -> Profile {
        try await supabase.from("profiles")
            .update(update)
            .eq("id", value: userId)
            .select()
            .single()
            .execute().value
    }

    // MARK: Email reminders

    /// Sends the OpenThanks claim email to the pending recipient
    /// (`POST /api/gratitudes/resend-email` on openthanks.com).
    static func sendEmailReminder(gratitudeId: UUID) async throws {
        guard let session = try? await supabase.auth.session else {
            throw URLError(.userAuthenticationRequired)
        }

        var request = URLRequest(
            url: AppConfig.webAppURL.appending(path: "api/gratitudes/resend-email")
        )
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(["gratitudeId": gratitudeId.uuidString])

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200..<300).contains(http.statusCode) else {
            struct APIError: Decodable { let error: String? }
            let message = (try? JSONDecoder().decode(APIError.self, from: data))?.error
            throw NSError(
                domain: "OpenThanks",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: message ?? "Couldn't send the email reminder."]
            )
        }
    }

    // MARK: Nonprofits

    /// Nonprofit lookup via the web app's public search endpoint
    /// (ProPublica Nonprofit Explorer under the hood).
    static func searchNonprofits(query: String) async throws -> [NonprofitOrg] {
        var components = URLComponents(url: AppConfig.webAppURL.appending(path: "api/nonprofits/search"),
                                       resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        let (data, _) = try await URLSession.shared.data(from: components.url!)
        struct Response: Decodable { let organizations: [NonprofitOrg] }
        return try JSONDecoder().decode(Response.self, from: data).organizations
    }
}
