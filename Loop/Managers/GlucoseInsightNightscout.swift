//
//  GlucoseInsightNightscout.swift
//  Loop
//
//  Shares the glucose insight with LoopFollow through Nightscout. It is one document in the food
//  collection, the collection both apps already write for favorite foods, replaced on every
//  upload. It has no name and no carbs, so neither app, nor Nightscout's food editor, takes it for
//  a food.
//
//  Nightscout up to 15.0.6 finds the document to replace by `_id` *and* `created_at`, and stamps
//  a missing `created_at` with the time of the request. So the document carries a fixed
//  `created_at`, and one already stored under another is deleted and put back once.
//

import CryptoKit
import Foundation
import LoopKit
import os.log

/// The insight as it goes to Nightscout.
struct GlucoseInsightDocument: Codable, Equatable {
    /// "loopinsight1" in hex: a fixed object id, so each upload replaces the one before.
    static let id = "6c6f6f70696e736967687431"
    static let documentType = "loopInsight"
    static let currentVersion = 1
    /// Never changes, so Nightscout up to 15.0.6 finds the stored document by it.
    static let createdAt = "2026-01-01T00:00:00.000Z"

    struct Usage: Codable, Equatable {
        var calls: Int
        var dollars: Double
    }

    var type = Self.documentType
    var version = Self.currentVersion
    var uploadedAt: Date
    var aiEnabled: Bool
    var aiUsageToday: Usage
    var insight: GlucoseInsightStatus

    /// The status without what LoopFollow doesn't show: the weeks' meal list is only for the dose advice.
    init(status: GlucoseInsightStatus, aiEnabled: Bool, usage: AIDailyUsage, now: Date) {
        var status = status
        status.longTerm?.meals = []
        self.uploadedAt = now
        self.aiEnabled = aiEnabled
        self.aiUsageToday = Usage(calls: usage.byTier.values.reduce(0) { $0 + $1.calls }, dollars: (usage.dollars * 100).rounded() / 100)
        self.insight = status
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    /// The document as Nightscout stores it, with its fixed `_id` and `created_at`.
    func json() throws -> [String: Any] {
        guard var object = try JSONSerialization.jsonObject(with: Self.encoder().encode(self)) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        object["_id"] = Self.id
        object["created_at"] = Self.createdAt
        return object
    }
}

/// How the last upload went, for the insight tab.
enum GlucoseInsightSharing: Equatable {
    case shared(Date)
    case failed(String, Date)
}

/// Puts the insight in Nightscout when it has changed.
@MainActor
final class GlucoseInsightUploader {
    enum UploadError: LocalizedError, Equatable {
        case noNightscout
        case http(Int)

        var errorDescription: String? {
            switch self {
            case .noNightscout:
                return String(localized: "Nightscout is not set up.", comment: "Glucose insight sharing error: no Nightscout credentials")
            case let .http(status):
                return String(format: NSLocalizedString("Nightscout answered %d.", comment: "Glucose insight sharing error: Nightscout refused the upload (1: HTTP status)"), status)
            }
        }
    }

    private let log = OSLog(category: "GlucoseInsightUploader")
    private var lastUploaded: GlucoseInsightStatus?
    private var task: Task<Void, Never>?
    /// Told how each upload went.
    var onResult: (GlucoseInsightSharing) -> Void = { _ in }

    /// Uploads when the status has changed since the last upload, or always with `force` (LoopFollow
    /// asked for a fresh look and waits for a newer upload).
    func upload(_ status: GlucoseInsightStatus, aiEnabled: Bool, usage: AIDailyUsage, now: Date = Date(), force: Bool = false) {
        guard force || status != lastUploaded, status.longTerm != nil || status.today != nil else { return }
        let document = GlucoseInsightDocument(status: status, aiEnabled: aiEnabled, usage: usage, now: now)
        task?.cancel()
        task = Task {
            do {
                try await Self.put(document)
                self.lastUploaded = status
                self.onResult(.shared(Date()))
            } catch is CancellationError {
            } catch {
                self.log.error("Uploading the insight failed: %{public}@", String(describing: error))
                self.onResult(.failed(error.localizedDescription, Date()))
            }
        }
    }

    private static func put(_ document: GlucoseInsightDocument) async throws {
        guard let credentials = try? KeychainManager().getNightscoutCredentials(), !credentials.apiSecret.isEmpty else {
            throw UploadError.noNightscout
        }
        let body = try JSONSerialization.data(withJSONObject: document.json())
        do {
            try await send("api/v1/food/", method: "PUT", body: body, credentials: credentials)
        } catch UploadError.http(let status) where status >= 500 {
            // Nightscout up to 15.0.6 can't replace a document stored under another
            // `created_at` (the first upload got the server's time) and fails on the duplicate
            // `_id`. Once it is deleted and put back, it carries the fixed `created_at`.
            try await send("api/v1/food/\(GlucoseInsightDocument.id)", method: "DELETE", body: nil, credentials: credentials)
            try await send("api/v1/food/", method: "PUT", body: body, credentials: credentials)
        }
    }

    private static func send(_ path: String, method: String, body: Data?, credentials: (siteURL: URL, apiSecret: String)) async throws {
        var request = URLRequest(url: credentials.siteURL.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = 60
        request.setValue(Insecure.SHA1.hash(data: Data(credentials.apiSecret.utf8)).map { String(format: "%02x", $0) }.joined(), forHTTPHeaderField: "api-secret")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (_, response) = try await URLSession.shared.data(for: request)
        try Task.checkCancellation()
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw UploadError.http(http.statusCode)
        }
    }
}

/// LoopFollow asks for a fresh insight with an «Insight Refresh» treatment. Loop looks for one
/// after a loop (at most every two minutes), takes it away and does a fresh look; LoopFollow waits
/// for a newer upload. Asking costs at most an AI call within the daily ceilings, so it is not signed.
@MainActor
final class GlucoseInsightRefreshRequests {
    static let eventType = "Insight Refresh"
    /// Older requests are left alone: LoopFollow gave up waiting long ago.
    static let maximumAge: TimeInterval = .minutes(20)

    private let log = OSLog(category: "GlucoseInsightRefreshRequests")
    private var handled: Set<String> = []

    /// The id of a request not yet handled, which is then removed from Nightscout.
    func pending(now: Date) async -> String? {
        guard let credentials = try? KeychainManager().getNightscoutCredentials(), !credentials.apiSecret.isEmpty else { return nil }
        let secretHash = Insecure.SHA1.hash(data: Data(credentials.apiSecret.utf8)).map { String(format: "%02x", $0) }.joined()
        var components = URLComponents(url: credentials.siteURL.appendingPathComponent("api/v1/treatments.json"), resolvingAgainstBaseURL: false)!
        let since = ISO8601DateFormatter().string(from: now.addingTimeInterval(-Self.maximumAge))
        components.queryItems = [
            URLQueryItem(name: "find[eventType]", value: Self.eventType),
            URLQueryItem(name: "find[created_at][$gte]", value: since),
            URLQueryItem(name: "count", value: "5"),
        ]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20
        request.setValue(secretHash, forHTTPHeaderField: "api-secret")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true,
              let treatments = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
        else { return nil }

        let ids = treatments.compactMap { $0["_id"] as? String }
        for id in ids {
            var delete = URLRequest(url: credentials.siteURL.appendingPathComponent("api/v1/treatments/\(id)"))
            delete.httpMethod = "DELETE"
            delete.timeoutInterval = 20
            delete.setValue(secretHash, forHTTPHeaderField: "api-secret")
            _ = try? await URLSession.shared.data(for: delete)
        }
        guard let fresh = ids.first(where: { !handled.contains($0) }) else { return nil }
        handled.formUnion(ids)
        return fresh
    }
}

/// What the family says about the insight from LoopFollow: a thumbs up or down on the assessment
/// of now or the AI's points, yes or no to something the AI learned, or a fact to remember. Each is
/// an «Insight Feedback» treatment that Loop reads after a loop and removes.
@MainActor
final class GlucoseInsightFeedbackInbox {
    static let eventType = "Insight Feedback"
    static let maximumAge: TimeInterval = .hours(24)

    struct Message: Equatable {
        enum Action: String {
            case rateNow = "now"
            case rateText = "text"
            case accept
            case dismiss
            case note
            /// The set for the coming day (`text`: kindergarten, home or auto), or the sets on or off (on, off).
            case day
            /// Turn on the suggestion whose `remoteID` is `target`, or undo it.
            case activate
            case undo
            /// Hold back the board change `target`, or mark it as not useful or wrong (`text`:
            /// held, notUseful, wrong or none to put it back; `until` for held).
            case decide
            /// Turn on a change the AI chat proposed (`text`: the proposal as JSON, `target` its id).
            case proposal
            /// Change the high watch (`text`: "mode:suggest", "followsAI:on", "allDay:off", comma-separated).
            case watch
            /// Go through the settings again now.
            case review
        }

        var id: String
        var action: Action
        var helpful: Bool?
        var comment: String?
        /// The assessment or learned fact it is about.
        var target: String?
        var text: String?
        /// When LoopFollow sent it.
        var date: Date? = nil
        /// How long a change is held back.
        var until: Date? = nil
    }

    private var handled: Set<String> = []

    nonisolated static func message(from treatment: [String: Any]) -> Message? {
        guard let id = treatment["_id"] as? String,
              let action = (treatment["action"] as? String).flatMap(Message.Action.init(rawValue:))
        else { return nil }
        func text(_ key: String, limit: Int = 500) -> String? {
            (treatment[key] as? String).map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit)) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        func date(_ key: String) -> Date? {
            (treatment[key] as? String).flatMap { string -> Date? in
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                return formatter.date(from: string) ?? ISO8601DateFormatter().date(from: string)
            }
        }
        return Message(id: id, action: action, helpful: treatment["helpful"] as? Bool, comment: text("comment"), target: text("target"), text: text("text", limit: action == .proposal ? 2000 : 500), date: date("created_at"), until: date("until"))
    }

    /// The messages not yet handled, oldest first; they are removed from Nightscout.
    func pending(now: Date) async -> [Message] {
        guard let credentials = try? KeychainManager().getNightscoutCredentials(), !credentials.apiSecret.isEmpty else { return [] }
        let secretHash = Insecure.SHA1.hash(data: Data(credentials.apiSecret.utf8)).map { String(format: "%02x", $0) }.joined()
        var components = URLComponents(url: credentials.siteURL.appendingPathComponent("api/v1/treatments.json"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "find[eventType]", value: Self.eventType),
            URLQueryItem(name: "find[created_at][$gte]", value: ISO8601DateFormatter().string(from: now.addingTimeInterval(-Self.maximumAge))),
            URLQueryItem(name: "count", value: "20"),
        ]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20
        request.setValue(secretHash, forHTTPHeaderField: "api-secret")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true,
              let treatments = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
        else { return [] }

        let messages = treatments.reversed().compactMap(Self.message(from:))
        for id in treatments.compactMap({ $0["_id"] as? String }) {
            var delete = URLRequest(url: credentials.siteURL.appendingPathComponent("api/v1/treatments/\(id)"))
            delete.httpMethod = "DELETE"
            delete.timeoutInterval = 20
            delete.setValue(secretHash, forHTTPHeaderField: "api-secret")
            _ = try? await URLSession.shared.data(for: delete)
        }
        let fresh = messages.filter { !handled.contains($0.id) }
        handled.formUnion(messages.map(\.id))
        return fresh
    }
}
