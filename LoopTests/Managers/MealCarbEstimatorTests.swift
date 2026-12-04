//
//  MealCarbEstimatorTests.swift
//  LoopTests
//
//  The estimate goes straight into a carb entry, so what the app does with an odd answer —
//  an absorption time outside Loop's range, two emoji, a refusal, a broken body — is pinned here.
//

import XCTest
import LoopKit
import UIKit
@testable import Loop

final class MealCarbEstimatorTests: XCTestCase {
    private let range = TimeInterval(minutes: 30)...TimeInterval(hours: 8)

    private func completion(content: String) -> Data {
        let body: [String: Any] = ["choices": [["message": ["role": "assistant", "content": content]]]]
        return try! JSONSerialization.data(withJSONObject: body)
    }

    private let estimateJSON = """
        {"name":"Brødskive med melk","emoji":"🥪","carbs_grams":28.64,"absorption_hours":3,
         "items":[{"food":"Grovbrød","amount":"1 skive","carbs_grams":18.64},{"food":"Melk","amount":"1 glass","carbs_grams":10}],
         "assumptions":["Antatt et lite glass melk."],"confidence":"medium"}
        """

    func testParsesCompletion() throws {
        let estimate = try MealCarbEstimator.parseResponse(completion(content: estimateJSON))
        XCTAssertEqual(estimate.name, "Brødskive med melk")
        XCTAssertEqual(estimate.items.count, 2)
        XCTAssertEqual(estimate.confidence, .medium)
        XCTAssertEqual(estimate.roundedCarbs, 28.6)
        XCTAssertEqual(estimate.absorptionTime(in: range), .hours(3))
    }

    func testItemsMayCarryCarbsPer100g() throws {
        // Older estimates (and the one above) have none; a new one says what to multiply a weight by.
        XCTAssertNil(try MealCarbEstimator.parseResponse(completion(content: estimateJSON)).items[0].carbsPer100g)

        let json = """
            {"name":"Grovt rundstykke","emoji":"🥯","carbs_grams":28.7,"absorption_hours":2.5,
             "items":[{"food":"Grovt rundstykke med havregryn","amount":"1 stk, ca. 70 g","carbs_grams":28.7,"carbs_per_100g":41}],
             "assumptions":[],"confidence":"medium"}
            """
        let estimate = try MealCarbEstimator.parseResponse(completion(content: json))
        XCTAssertEqual(estimate.items[0].carbsPer100g, 41)
    }

    func testTheSchemaAsksForCarbsPer100gOnEveryItem() throws {
        let body = MealCarbEstimator.requestBody(conversation: [MealCarbEstimator.Message(role: "user", content: "Hvor mye kh i en nonstop?")])
        let format = try XCTUnwrap(body["response_format"] as? [String: Any])
        let schema = try XCTUnwrap((format["json_schema"] as? [String: Any])?["schema"] as? [String: Any])
        let items = try XCTUnwrap(((schema["properties"] as? [String: Any])?["items"] as? [String: Any])?["items"] as? [String: Any])
        XCTAssertEqual(items["required"] as? [String], ["food", "amount", "carbs_grams", "carbs_per_100g"])
    }

    func testAbsorptionTimeIsHeldToLoopsRange() {
        var estimate = try! MealCarbEstimator.parseResponse(completion(content: estimateJSON))
        estimate.absorptionHours = 12
        XCTAssertEqual(estimate.absorptionTime(in: range), .hours(8))
        estimate.absorptionHours = 0
        XCTAssertEqual(estimate.absorptionTime(in: range), .minutes(30))
        estimate.absorptionHours = .nan
        XCTAssertEqual(estimate.absorptionTime(in: range), .minutes(30))
    }

    func testNegativeCarbsBecomeZero() {
        var estimate = try! MealCarbEstimator.parseResponse(completion(content: estimateJSON))
        estimate.carbsGrams = -4
        XCTAssertEqual(estimate.roundedCarbs, 0)
    }

    func testKeepsOnlyTheFirstEmoji() {
        var estimate = try! MealCarbEstimator.parseResponse(completion(content: estimateJSON))
        estimate.emoji = " 🍕🥤 "
        XCTAssertEqual(estimate.foodTypeEmoji, "🍕")
        estimate.emoji = "👨‍👩‍👧 x"
        XCTAssertEqual(estimate.foodTypeEmoji, "👨‍👩‍👧")
        estimate.emoji = ""
        XCTAssertEqual(estimate.foodTypeEmoji, "🍽️")
    }

    func testRefusalIsAnError() {
        let body: [String: Any] = ["choices": [["message": ["role": "assistant", "content": NSNull(), "refusal": "No."]]]]
        let data = try! JSONSerialization.data(withJSONObject: body)
        XCTAssertThrowsError(try MealCarbEstimator.parseResponse(data)) { error in
            XCTAssertEqual(error.localizedDescription, "No.")
        }
    }

    func testUnreadableContentIsAnError() {
        XCTAssertThrowsError(try MealCarbEstimator.parseResponse(completion(content: "about 30 g")))
        XCTAssertThrowsError(try MealCarbEstimator.parseResponse(Data("not json".utf8)))
    }

    func testFollowUpCarriesTheEarlierEstimate() throws {
        let estimate = try MealCarbEstimator.parseResponse(completion(content: estimateJSON))
        let message = MealCarbEstimator.assistantMessage(for: estimate)
        XCTAssertEqual(message.role, "assistant")
        let decoded = try JSONDecoder().decode(MealCarbEstimate.self, from: Data(message.content.utf8))
        XCTAssertEqual(decoded, estimate)
    }

    func testRequestBodyPutsSystemPromptFirstAndAsksForTheSchema() throws {
        let conversation = [MealCarbEstimator.Message(role: "user", content: "pizza")]
        let body = MealCarbEstimator.requestBody(conversation: conversation)
        let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
        XCTAssertEqual(messages.map { $0["role"] }, ["system", "user"])
        XCTAssertEqual(messages.last?["content"], "pizza")
        let format = try XCTUnwrap(body["response_format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "json_schema")
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: body))
    }

    func testTheChildProfileGoesWithTheSystemPrompt() throws {
        let conversation = [MealCarbEstimator.Message(role: "user", content: "3 kjeks")]
        let body = MealCarbEstimator.requestBody(conversation: conversation, childProfile: "Walter, 4 år, 17 kg")
        let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
        XCTAssertTrue(messages.first?["content"]?.hasSuffix("What the caregiver has written about the child: Walter, 4 år, 17 kg") == true)
        let without = try XCTUnwrap(MealCarbEstimator.requestBody(conversation: conversation, childProfile: " ")["messages"] as? [[String: String]])
        XCTAssertFalse(without.first?["content"]?.contains("written about the child") == true)
        XCTAssertEqual(body["reasoning_effort"] as? String, "low")
    }

    func testPhotosGoAfterTheTextAsImageParts() throws {
        let photo = Data([0xFF, 0xD8, 0xFF])
        let conversation = [MealCarbEstimator.Message(role: "user", content: "middag", images: [photo, photo])]
        let body = MealCarbEstimator.requestBody(conversation: conversation)
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertTrue(messages.first?["content"] is String, "the system prompt stays plain text")
        let parts = try XCTUnwrap(messages.last?["content"] as? [[String: Any]])
        XCTAssertEqual(parts.map { $0["type"] as? String }, ["text", "image_url", "image_url"])
        XCTAssertEqual(parts.first?["text"] as? String, "middag")
        let image = try XCTUnwrap(parts.last?["image_url"] as? [String: String])
        XCTAssertEqual(image["url"], "data:image/jpeg;base64,\(photo.base64EncodedString())")
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: body))
    }

    func testPhotosWithoutTextSendNoEmptyTextPart() throws {
        let conversation = [MealCarbEstimator.Message(role: "user", content: "", images: [Data([1])])]
        let messages = try XCTUnwrap(MealCarbEstimator.requestBody(conversation: conversation)["messages"] as? [[String: Any]])
        let parts = try XCTUnwrap(messages.last?["content"] as? [[String: Any]])
        XCTAssertEqual(parts.map { $0["type"] as? String }, ["image_url"])
    }

    func testPreparedPhotoIsScaledDownToJPEG() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4000, height: 3000), format: {
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1
            return format
        }()).image { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4000, height: 3000))
        }
        let data = try XCTUnwrap(MealCarbEstimator.preparedPhoto(image))
        XCTAssertEqual(Array(data.prefix(2)), [0xFF, 0xD8], "JPEG")
        let prepared = try XCTUnwrap(UIImage(data: data))
        XCTAssertEqual(prepared.size.width * prepared.scale, 1024)
        XCTAssertEqual(prepared.size.height * prepared.scale, 768)
    }

    func testServerErrorMessageIsShown() async {
        StubURLProtocol.response = (401, Data(#"{"error":{"message":"Incorrect API key provided"}}"#.utf8))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let estimator = MealCarbEstimator(apiKey: "sk-ant-test", session: URLSession(configuration: configuration))

        do {
            _ = try await estimator.estimate(conversation: [.init(role: "user", content: "eple")])
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Incorrect API key provided")
        }
        XCTAssertEqual(StubURLProtocol.lastRequest?.value(forHTTPHeaderField: "x-api-key"), "sk-ant-test")
        XCTAssertEqual(StubURLProtocol.lastRequest?.url?.host, "api.anthropic.com")
    }

    // MARK: Web search and known carbs

    func testAnAnswerAfterASearchIsReadFromTheTextAroundIt() throws {
        let answer = "Jeg fant Tine Yoghurt Junior på tine.no.\n\n" + estimateJSON
        let estimate = try MealCarbEstimator.parseResponse(completion(content: answer))
        XCTAssertEqual(estimate.roundedCarbs, 28.6)
    }

    func testTheSearchRequestHasTheToolAndNoEnforcedSchema() throws {
        let body = MealCarbEstimator.requestBody(conversation: [.init(role: "user", content: "Tine Yoghurt Junior klemmepose")], webSearch: true)
        XCTAssertEqual(body["web_search"] as? Bool, true)
        XCTAssertNil(body["response_format"])
        let claude = AIChat.claudeRequest(from: body)
        let tool = try XCTUnwrap((claude["tools"] as? [[String: Any]])?.first)
        XCTAssertEqual(tool["type"] as? String, "web_search_20260209")
        XCTAssertNil((claude["output_config"] as? [String: Any])?["format"])
        // Without search the schema is enforced, and asks for the absorption reason.
        let plain = AIChat.claudeRequest(from: MealCarbEstimator.requestBody(conversation: [.init(role: "user", content: "eple")]))
        XCTAssertNil(plain["tools"])
        let format = try XCTUnwrap((plain["output_config"] as? [String: Any])?["format"] as? [String: Any])
        XCTAssertTrue(((format["schema"] as? [String: Any])?["required"] as? [String])?.contains("absorption_reason") == true)
    }

    func testAPausedSearchIsNoAnswer() throws {
        let paused = #"{"content":[{"type":"server_tool_use"},{"type":"text","text":"Søker …"}],"stop_reason":"pause_turn"}"#
        let completion = try AIChat.completion(fromClaude: Data(paused.utf8))
        XCTAssertThrowsError(try MealCarbEstimator.parseResponse(completion))
    }

    func testKnownCarbsAreHandedOnAsTheNumberToUse() {
        XCTAssertTrue(MealCarbEstimator.knownCarbsNote(11).contains("11 g"))
    }
}

private final class StubURLProtocol: URLProtocol {
    static var response: (Int, Data) = (200, Data())
    static var lastRequest: URLRequest?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lastRequest = request
        let (status, data) = Self.response
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
