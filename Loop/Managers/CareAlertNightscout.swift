//
//  CareAlertNightscout.swift
//  Loop
//
//  How the alerts reach LoopFollow and back, all through Nightscout like the insight:
//  - each LoopFollow puts one «loopAlertSubscription» document in the food collection: who it
//    is, what it wants, and its push address, encrypted with the secret in Loop's QR code;
//  - Loop pushes straight to it (APNs), with LoopFollow's own key from that address;
//  - a tap in LoopFollow comes back as an «Alert Ack» treatment, a change to the shared rules as
//    «Alert Settings»; Loop reads them and removes them;
//  - Loop puts the state (rules, episodes, whom it reaches) in one «loopAlertState» document;
//  - an expired pod that still delivers is in that document too (`pod`), and «Alert Settings» with
//    `podQuiet` asks Loop to stop its beeping.
//

import CryptoKit
import Foundation
import LoopKit
import os.log

/// LoopFollow's push address; the same keys as the remote commands' return address.
struct CareAlertPushAddress: Codable, Equatable {
    let productionEnvironment: Bool
    let deviceToken: String
    let bundleId: String
    let teamId: String
    let keyId: String
    let apnsKey: String

    enum CodingKeys: String, CodingKey {
        case productionEnvironment = "production_environment"
        case deviceToken = "device_token"
        case bundleId = "bundle_id"
        case teamId = "team_id"
        case keyId = "key_id"
        case apnsKey = "apns_key"
    }
}

struct CareAlertSubscriber: Equatable, Identifiable {
    var id: String
    var delivery: CareAlertDelivery
    /// Critical alerts are on there (Apple granted them and the phone allows them).
    var criticalReady = false
    /// nil when it could not be read (the QR secret differs, or it is damaged).
    var address: CareAlertPushAddress?
    var updatedAt: Date?
}

/// What Loop last managed with each LoopFollow, for the state document and the settings screen.
struct CareAlertSubscriberStatus: Codable, Equatable {
    var id: String
    var person: String
    var lastPushAt: Date?
    var lastStatus: Int?
    var error: String?
}

enum CareAlertCrypto {
    /// SHA256 of "loop-alerts:" + the `secret` in Loop's QR code.
    static func key(secret: String) -> SymmetricKey {
        SymmetricKey(data: SHA256.hash(data: Data(("loop-alerts:" + secret).utf8)))
    }

    static func open(_ base64: String, secret: String) throws -> CareAlertPushAddress {
        guard let combined = Data(base64Encoded: base64), combined.count > 28 else { throw CocoaError(.coderReadCorrupt) }
        let box = try AES.GCM.SealedBox(combined: combined)
        let data = try AES.GCM.open(box, using: key(secret: secret))
        return try JSONDecoder().decode(CareAlertPushAddress.self, from: data)
    }

    static func seal(_ address: CareAlertPushAddress, secret: String, nonce: AES.GCM.Nonce = AES.GCM.Nonce()) throws -> String {
        let data = try JSONEncoder().encode(address)
        let box = try AES.GCM.seal(data, using: key(secret: secret), nonce: nonce)
        guard let combined = box.combined else { throw CocoaError(.coderInvalidValue) }
        return combined.base64EncodedString()
    }

    /// The secret LoopFollow scanned, from Nightscout's remote control settings.
    static func secret() -> String? {
        (try? KeychainManager().getGenericPasswordForService("OTPSecretKeyService")).flatMap { $0.isEmpty ? nil : $0 }
    }
}

// MARK: - Nightscout

enum CareAlertNightscout {
    static let subscriptionType = "loopAlertSubscription"
    static let stateType = "loopAlertState"
    static let stateID = "6c6f6f70616c657274733031" // "loopalerts01"
    static let ackEventType = "Alert Ack"
    static let settingsEventType = "Alert Settings"
    /// A fixed date: Nightscout up to 15.0.6 can't replace a document stored under another `created_at`.
    static let fixedCreatedAt = "2026-01-01T00:00:00.000Z"

    struct Ack: Equatable {
        var treatmentID: String
        var alertID: String
        var by: String
    }

    /// What LoopFollow asks Loop to change, each part only when it is there: the shared rules, the
    /// switch for everyone, how the Loop phone itself wants each kind, and the Loop phone's mute.
    struct SettingsChange: Equatable {
        enum Mute: Equatable {
            case on(until: Date?)
            case off
        }

        var treatmentID: String
        var date: Date
        var by: String?
        var rules: [CareAlertRule] = []
        var enabled: Bool?
        var night: CareAlertNight?
        var choices: [CareAlertKind: CareAlertChoice] = [:]
        var mute: Mute?
        /// Stop an expired pod's beeping (`podQuiet`): not a setting, but it comes the same way.
        var podQuiet = false

        var isEmpty: Bool { rules.isEmpty && enabled == nil && night == nil && choices.isEmpty && mute == nil && !podQuiet }
    }

    /// What this Loop takes in «Alert Settings», for LoopFollow to know which controls to show.
    static let remoteParts = ["rules", "enabled", "loopPhone", "mute", "pod"]

    enum NightscoutError: Error, Equatable {
        case noNightscout
        case http(Int)
    }

    private static let log = OSLog(category: "CareAlertNightscout")

    static func dateString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    static func date(_ string: String?) -> Date? {
        guard let string else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: string) ?? ISO8601DateFormatter().date(from: string)
    }

    // MARK: Parsing (tested without a network)

    static func subscriber(from document: [String: Any], secret: String?) -> CareAlertSubscriber? {
        guard document["type"] as? String == subscriptionType, let id = document["_id"] as? String else { return nil }
        let delivery: CareAlertDelivery
        if let data = try? JSONSerialization.data(withJSONObject: document), let decoded = try? JSONDecoder().decode(CareAlertDelivery.self, from: data) {
            delivery = decoded
        } else {
            delivery = CareAlertDelivery(person: "?", night: .standard, choices: [:])
        }
        let address = (document["push"] as? String).flatMap { sealed in secret.flatMap { try? CareAlertCrypto.open(sealed, secret: $0) } }
        return CareAlertSubscriber(id: id, delivery: delivery, criticalReady: document["criticalReady"] as? Bool ?? false, address: address, updatedAt: date(document["updatedAt"] as? String))
    }

    static func ack(from treatment: [String: Any]) -> Ack? {
        guard let id = treatment["_id"] as? String, let alertID = treatment["alertID"] as? String, !alertID.isEmpty else { return nil }
        let by = (treatment["by"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(40)) } ?? "LoopFollow"
        return Ack(treatmentID: id, alertID: alertID, by: by)
    }

    static func settings(from treatment: [String: Any], now: Date = Date()) -> SettingsChange? {
        guard let id = treatment["_id"] as? String else { return nil }
        let by = (treatment["by"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(40)) }
        var change = SettingsChange(treatmentID: id, date: date(treatment["created_at"] as? String) ?? .distantPast, by: by)
        if let raw = treatment["rules"], JSONSerialization.isValidJSONObject(raw), let data = try? JSONSerialization.data(withJSONObject: raw) {
            change.rules = CareAlertRule.decodeList(data)
        }
        change.enabled = treatment["enabled"] as? Bool
        if let phone = treatment["loopPhone"] as? [String: Any] {
            if let night = phone["night"] as? [String: Any],
               let start = (night["start"] as? NSNumber)?.intValue, let end = (night["end"] as? NSNumber)?.intValue,
               (0..<1440).contains(start), (0..<1440).contains(end) {
                change.night = CareAlertNight(start: start, end: end)
            }
            for (key, raw) in (phone["delivery"] as? [String: Any]) ?? [:] {
                guard let kind = CareAlertKind(rawValue: key), let choice = CareAlertChoice.decode(raw, kind: kind) else { continue }
                change.choices[kind] = choice
            }
        }
        if let mute = treatment["loopPhoneMute"] as? [String: Any], let on = mute["on"] as? Bool {
            if !on {
                change.mute = .off
            } else if let text = mute["until"] as? String {
                // An end that can't be read, or has passed, mutes nothing: never longer than asked for.
                if let until = date(text), until > now { change.mute = .on(until: until) }
            } else {
                change.mute = .on(until: nil)
            }
        }
        change.podQuiet = treatment["podQuiet"] as? Bool ?? false
        return change.isEmpty ? nil : change
    }

    static func stateDocument(enabled: Bool, rules: [CareAlertKind: CareAlertRule], loopPhone: CareAlertDelivery, mute: CareAlertMute? = nil, pod: [String: Any]? = nil, timeInRange: [String: Any]? = nil, state: CareAlertState, subscribers: [CareAlertSubscriberStatus], now: Date) throws -> [String: Any] {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(dateString(date))
        }
        func json<T: Encodable>(_ value: T) throws -> Any {
            try JSONSerialization.jsonObject(with: encoder.encode(value), options: [.fragmentsAllowed])
        }
        var episodes: [[String: Any]] = []
        for episode in state.episodes {
            var item: [String: Any] = [
                "id": episode.id,
                "kind": episode.kind.rawValue,
                "startedAt": dateString(episode.startedAt),
                "pushes": episode.pushes,
            ]
            item["endedAt"] = episode.endedAt.map(dateString) ?? NSNull()
            item["glucose"] = episode.glucose ?? NSNull()
            item["latestGlucose"] = episode.latestGlucose ?? NSNull()
            item["lastPushAt"] = episode.lastPushAt.map(dateString) ?? NSNull()
            item["ackAt"] = episode.ackAt.map(dateString) ?? NSNull()
            item["ackBy"] = episode.ackBy ?? NSNull()
            item["quietUntil"] = episode.quietUntil.map(dateString) ?? NSNull()
            episodes.append(item)
        }
        var muted: Any = NSNull()
        if let mute, mute.isActive(at: now) {
            muted = ["since": dateString(mute.since), "until": mute.until.map(dateString) ?? NSNull(), "by": mute.by ?? NSNull()] as [String: Any]
        }
        return [
            "_id": stateID,
            "type": stateType,
            "version": 1,
            "created_at": fixedCreatedAt,
            "updatedAt": dateString(now),
            "enabled": enabled,
            "rules": try json(CareAlertKind.allCases.map { (rules[$0] ?? .standard($0)).clamped() }),
            "loopPhone": try json(loopPhone),
            "loopPhoneMute": muted,
            // An expired pod that still delivers, and its beeping: see PodExpiry.
            "pod": pod ?? NSNull(),
            // The range time in range is counted in, set in Loop, for every LoopFollow (mg/dL).
            "timeInRange": timeInRange ?? NSNull(),
            "remote": remoteParts,
            "episodes": episodes,
            "subscribers": try json(subscribers),
        ]
    }

    // MARK: Network

    private static func credentials() throws -> (siteURL: URL, secretHash: String) {
        guard let credentials = try? KeychainManager().getNightscoutCredentials(), !credentials.apiSecret.isEmpty else {
            throw NightscoutError.noNightscout
        }
        let hash = Insecure.SHA1.hash(data: Data(credentials.apiSecret.utf8)).map { String(format: "%02x", $0) }.joined()
        return (credentials.siteURL, hash)
    }

    private static func request(_ path: String, query: [URLQueryItem] = [], method: String = "GET", body: Data? = nil) async throws -> Data {
        let credentials = try credentials()
        var components = URLComponents(url: credentials.siteURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue(credentials.secretHash, forHTTPHeaderField: "api-secret")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NightscoutError.http(http.statusCode)
        }
        return data
    }

    static func fetchSubscribers() async throws -> [CareAlertSubscriber] {
        let data = try await request("api/v1/food.json")
        let documents = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
        let secret = CareAlertCrypto.secret()
        return documents.compactMap { subscriber(from: $0, secret: secret) }
    }

    private static func treatments(_ eventType: String, since: Date) async throws -> [[String: Any]] {
        let data = try await request("api/v1/treatments.json", query: [
            URLQueryItem(name: "find[eventType]", value: eventType),
            URLQueryItem(name: "find[created_at][$gte]", value: ISO8601DateFormatter().string(from: since)),
            URLQueryItem(name: "count", value: "50"),
        ])
        return (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
    }

    private static func delete(_ treatments: [[String: Any]]) async {
        for id in treatments.compactMap({ $0["_id"] as? String }) {
            _ = try? await request("api/v1/treatments/\(id)", method: "DELETE")
        }
    }

    /// Confirmations from LoopFollow, oldest first; removed from Nightscout once read.
    static func takeAcks(now: Date) async -> [Ack] {
        guard let treatments = try? await treatments(ackEventType, since: now.addingTimeInterval(-.hours(6))), !treatments.isEmpty else { return [] }
        await delete(treatments)
        return treatments.reversed().compactMap(ack(from:))
    }

    /// The changes LoopFollow sent in the last hour, oldest first; all of them are removed.
    static func takeSettings(now: Date) async -> [SettingsChange] {
        guard let treatments = try? await treatments(settingsEventType, since: now.addingTimeInterval(-.hours(1))), !treatments.isEmpty else { return [] }
        await delete(treatments)
        return treatments.compactMap { settings(from: $0, now: now) }.sorted { $0.date < $1.date }
    }

    static func putState(_ document: [String: Any]) async throws {
        try await putFood(document, id: stateID)
        log.debug("Care alert state uploaded")
    }

    /// Puts one of Loop's documents in the food collection, replacing the one with the same id.
    static func putFood(_ document: [String: Any], id: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: document)
        do {
            _ = try await request("api/v1/food/", method: "PUT", body: body)
        } catch NightscoutError.http(let status) where status >= 500 {
            _ = try await request("api/v1/food/\(id)", method: "DELETE")
            _ = try await request("api/v1/food/", method: "PUT", body: body)
        }
    }
}

// MARK: - APNs

/// Sends a push straight to a LoopFollow, signed with LoopFollow's own key.
final class CareAlertPusher {
    struct Message: Equatable {
        var kind: CareAlertKind
        var episodeID: String
        var state: String
        var title: String
        var body: String
        /// The phone's level now; nil for a quiet update (seen by someone, over).
        var level: CareAlertLevel?
        var by: String?

        var passive: Bool { level == nil }
    }

    private struct CachedToken {
        var token: String
        var expires: Date
    }

    private var tokens: [String: CachedToken] = [:]
    private let log = OSLog(category: "CareAlertPusher")

    static func payload(_ message: Message) -> [String: Any] {
        var aps: [String: Any] = [
            "alert": ["title": message.title, "body": message.body],
            "interruption-level": message.passive ? "passive" : (message.level == .critical ? "critical" : "time-sensitive"),
            "thread-id": "loopAlert",
            // LoopFollow refreshes its card while the notification is shown.
            "content-available": 1,
        ]
        switch message.level {
        case .critical?: aps["sound"] = ["critical": 1, "name": message.kind.soundFile, "volume": 1.0] as [String: Any]
        case .sound?: aps["sound"] = message.kind.soundFile
        default: break
        }
        var alert: [String: Any] = ["id": message.episodeID, "kind": message.kind.rawValue, "state": message.state,
                                    "title": message.title, "body": message.body]
        alert["by"] = message.by ?? NSNull()
        if let level = message.level, level != .off { alert["level"] = level.rawValue }
        return ["aps": aps, "loopAlert": alert]
    }

    /// The HTTP status from Apple, or an error.
    func send(_ message: Message, to address: CareAlertPushAddress, now: Date = Date()) async throws -> Int {
        let token = try jwt(for: address, now: now)
        let host = address.productionEnvironment ? "https://api.push.apple.com" : "https://api.sandbox.push.apple.com"
        guard let url = URL(string: "\(host)/3/device/\(address.deviceToken)") else { throw CocoaError(.fileReadInvalidFileName) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("bearer \(token)", forHTTPHeaderField: "authorization")
        request.setValue(address.bundleId, forHTTPHeaderField: "apns-topic")
        request.setValue("alert", forHTTPHeaderField: "apns-push-type")
        request.setValue(message.passive ? "5" : "10", forHTTPHeaderField: "apns-priority")
        request.setValue(String(Int(now.timeIntervalSince1970) + 3600), forHTTPHeaderField: "apns-expiration")
        request.setValue("loopAlert.\(message.kind.rawValue)", forHTTPHeaderField: "apns-collapse-id")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try JSONSerialization.data(withJSONObject: Self.payload(message))
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 {
            log.error("APNs answered %d: %{public}@", status, String(decoding: data, as: UTF8.self))
            if status == 403 { tokens[address.keyId + address.teamId] = nil }
        }
        return status
    }

    private func jwt(for address: CareAlertPushAddress, now: Date) throws -> String {
        let cacheKey = address.keyId + address.teamId
        if let cached = tokens[cacheKey], cached.expires > now { return cached.token }
        let token = try Self.makeJWT(keyID: address.keyId, teamID: address.teamId, key: address.apnsKey, now: now)
        tokens[cacheKey] = CachedToken(token: token, expires: now.addingTimeInterval(50 * 60))
        return token
    }

    static func privateKey(_ text: String) throws -> P256.Signing.PrivateKey {
        var pem = text.replacingOccurrences(of: "\\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !pem.contains("BEGIN") {
            let body = pem.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\n", with: "")
            // PEM wants lines of 64 characters.
            var lines: [Substring] = []
            var rest = Substring(body)
            while !rest.isEmpty {
                lines.append(rest.prefix(64))
                rest = rest.dropFirst(64)
            }
            pem = "-----BEGIN PRIVATE KEY-----\n" + lines.joined(separator: "\n") + "\n-----END PRIVATE KEY-----"
        }
        return try P256.Signing.PrivateKey(pemRepresentation: pem)
    }

    static func makeJWT(keyID: String, teamID: String, key: String, now: Date) throws -> String {
        func base64URL(_ data: Data) -> String {
            data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        let header = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": keyID], options: [.sortedKeys])
        let claims = try JSONSerialization.data(withJSONObject: ["iss": teamID, "iat": Int(now.timeIntervalSince1970)], options: [.sortedKeys])
        let input = base64URL(header) + "." + base64URL(claims)
        let signature = try privateKey(key).signature(for: Data(input.utf8))
        return input + "." + base64URL(signature.rawRepresentation)
    }
}
