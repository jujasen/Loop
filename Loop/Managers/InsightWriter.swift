//
//  InsightWriter.swift
//  Loop
//
//  The AI's part of the insight: a headline and at most three points, from numbers worked out in
//  code (`InsightAnalysis`), what the family has said about him (`InsightProfile`) and how the
//  assessments have gone. It does not judge "now" and does not invent settings changes; both are
//  done in code. It may propose lasting facts it has learned, which the family confirms.
//

import Foundation

struct InsightAIText: Codable, Equatable {
    struct Highlight: Codable, Equatable, Hashable {
        enum Tone: String, Codable {
            case good
            case watch
            case problem
        }

        var title: String
        var detail: String
        var tone: Tone
    }

    var headline: String
    var highlights: [Highlight]
    var createdAt: Date
    /// Written by the deep model at night.
    var deep: Bool
    var feedback: InsightNowAssessment.Feedback?
}

/// Something the family said about the insight, kept for the AI to take into account.
struct InsightFeedbackNote: Codable, Equatable {
    var date: Date
    /// "nå" or "innsikt".
    var about: String
    /// What it was about, as shown.
    var shown: String
    var helpful: Bool
    var comment: String?
}

extension UserDefaults {
    private static let insightAssessmentsKey = "com.loopkit.Loop.insightAssessments"
    private static let insightFeedbackKey = "com.loopkit.Loop.insightFeedback"

    var insightAssessments: [InsightNowAssessment] {
        get {
            guard let data = data(forKey: Self.insightAssessmentsKey) else { return [] }
            return (try? JSONDecoder().decode([InsightNowAssessment].self, from: data)) ?? []
        }
        set { set(try? JSONEncoder().encode(newValue), forKey: Self.insightAssessmentsKey) }
    }

    var insightFeedback: [InsightFeedbackNote] {
        get {
            guard let data = data(forKey: Self.insightFeedbackKey) else { return [] }
            return (try? JSONDecoder().decode([InsightFeedbackNote].self, from: data)) ?? []
        }
        set { set(try? JSONEncoder().encode(Array(newValue.suffix(40))), forKey: Self.insightFeedbackKey) }
    }
}

struct InsightWriter {
    let chat: AIChat

    struct Result {
        var text: InsightAIText
        var learned: [String]
    }

    struct Input: Encodable {
        struct Profile: Encodable {
            var kindergartenDays: [String]
            var kindergartenMeals: [String]
            var notes: [String]
        }

        struct Slot: Encodable {
            var dayKind: String
            var meal: String
            var time: String
            var days: Int
            var endsAt: String
            var endHighDays: Int
            var lowDays: Int
            var medianStartMmol: Double?
            var medianPeakMmol: Double?
            var medianEndMmol: Double?
            var medianCarbsGrams: Double?
            var medianGramsPerUnitGiven: Double?
            var carbRatioSetting: Double?
            var lastDaysEndMmol: [Double?]
        }

        struct Meal: Encodable {
            var time: String
            var meal: String
            var foods: [String]
            var carbsGrams: Double
            var bolusUnits: Double
            var startMmol: Double?
            var peakMmol: Double?
            var endMmol: Double?
            var endsAt: String
            var lowestMmol: Double?
        }

        struct Recommendation: Encodable {
            var setting: String
            var hours: String
            var current: Double
            var proposed: Double
            var reason: String
            var stateNow: String
            /// "barnehage", "hjemme" or "begge" with two sets; nil with one.
            var forSet: String? = nil
        }

        struct BolusTiming: Encodable {
            var mealEntries: Int
            var withBolusAtEntry: Int
            var lateBolusMeals: [String]
        }

        struct Accuracy: Encodable {
            var kind: String
            var count: Int
            var right: Int
            var wrong: Int
        }

        struct Feedback: Encodable {
            var date: String
            var about: String
            var shown: String
            var helpful: Bool
            var comment: String?
        }

        var localTime: String
        var todayIs: String
        /// How Loop's settings are kept: one set, or one for kindergarten days and one for home days.
        var settingsSets: String? = nil
        var profile: Profile
        var kindergartenDaysSeen: Int
        var homeDaysSeen: Int
        var slots: [Slot]
        var nights: InsightNights?
        var bolusTiming: BolusTiming
        var recommendations: [Recommendation]
        var todayMeals: [Meal]
        var today: GlucoseInsightToday?
        var recentDays: [GlucoseInsightDay]
        var weeks: [GlucoseInsightWeek]
        var nowAssessment: String?
        var assessmentAccuracy: [Accuracy]
        var familyFeedback: [Feedback]
        /// The last hours as a whole, when they stand out (a long high, repeated lows).
        var lastHours: String? = nil
        /// Every setting, the high watch, the weeks and the last twelve hours, as on the board.
        var boardContext: String? = nil
    }

    static func input(analysis: InsightAnalysisReport, profile: InsightProfile, longTerm: GlucoseInsightLongTerm?, today: GlucoseInsightToday?, recommendations: [GlucoseInsightSuggestion], assessment: InsightNowAssessment?, accuracy: InsightAccuracy?, feedback: [InsightFeedbackNote], daySetInUse: InsightDayKind? = nil, board: InsightBoard? = nil, now: Date) -> Input {
        let weekdayNames = ["", "søndag", "mandag", "tirsdag", "onsdag", "torsdag", "fredag", "lørdag"]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "nb_NO")
        formatter.dateFormat = "EEE d. MMM HH:mm"

        return Input(
            localTime: GlucoseInsightWriter.localTime(now),
            todayIs: analysis.todayKind == .kindergarten ? "barnehagedag" : "hjemmedag",
            settingsSets: daySetInUse.map { "To sett i Loop: barnehage og hjemme. 06–17 kan være ulike, 17–06 er like i begge. I bruk nå: \($0 == .kindergarten ? "barnehage" : "hjemme")." } ?? InsightChat.setsRule(split: false),
            profile: Input.Profile(
                kindergartenDays: profile.kindergartenWeekdays.sorted { ($0 + 5) % 7 < ($1 + 5) % 7 }.compactMap { (1...7).contains($0) ? weekdayNames[$0] : nil },
                kindergartenMeals: profile.sortedMeals.map { "\($0.name) \(InsightAnalysis.clock($0.minuteOfDay))" },
                notes: profile.notes.map(\.text)
            ),
            kindergartenDaysSeen: analysis.kindergartenDays,
            homeDaysSeen: analysis.homeDays,
            slots: analysis.slots.map {
                Input.Slot(
                    dayKind: $0.dayKind == .kindergarten ? "barnehagedag" : "hjemmedag",
                    meal: $0.slotName,
                    time: $0.timeLabel,
                    days: $0.days,
                    endsAt: $0.endsAtNextMeal ? "ved neste måltid" : "3 timer etter",
                    endHighDays: $0.endHighDays,
                    lowDays: $0.lowDays,
                    medianStartMmol: $0.medianStartMmol,
                    medianPeakMmol: $0.medianPeakMmol,
                    medianEndMmol: $0.medianEndMmol,
                    medianCarbsGrams: $0.medianCarbsGrams,
                    medianGramsPerUnitGiven: $0.medianGramsPerUnit,
                    carbRatioSetting: $0.settingGramsPerUnit,
                    lastDaysEndMmol: $0.recentEnds
                )
            },
            nights: analysis.nights,
            bolusTiming: Input.BolusTiming(
                mealEntries: analysis.bolusTiming.entries,
                withBolusAtEntry: analysis.bolusTiming.withBolusAtEntry,
                lateBolusMeals: analysis.bolusTiming.lateMeals.suffix(5).map { formatter.string(from: $0) }
            ),
            recommendations: recommendations.map {
                Input.Recommendation(
                    setting: $0.setting.rawValue,
                    hours: "\(String(format: "%02d", $0.startHour))–\(String(format: "%02d", $0.endHour))",
                    current: $0.current,
                    proposed: $0.proposed,
                    reason: $0.reason,
                    stateNow: $0.state?.rawValue ?? "open",
                    forSet: daySetInUse == nil ? nil : ($0.dayKind == .kindergarten ? "barnehage" : $0.dayKind == .home ? "hjemme" : "begge")
                )
            },
            todayMeals: analysis.todayMeals.map {
                Input.Meal(
                    time: InsightAnalysis.clock(InsightAnalysis.minuteOfDay($0.date, calendar: .current)),
                    meal: $0.slotName,
                    foods: $0.foods,
                    carbsGrams: $0.carbsGrams,
                    bolusUnits: $0.bolusUnits,
                    startMmol: $0.startMmol,
                    peakMmol: $0.peakMmol,
                    endMmol: $0.end <= now ? $0.endMmol : nil,
                    endsAt: $0.endIsNextMeal ? "ved neste måltid" : "3 timer etter",
                    lowestMmol: $0.lowestMmol
                )
            },
            today: today.map { today in
                var today = today
                today.meals = []
                return today
            },
            recentDays: longTerm?.recentDays ?? [],
            weeks: longTerm?.weeks ?? [],
            nowAssessment: assessment.map { [InsightNowText.title($0), InsightNowText.detail($0)].compactMap { $0 }.joined(separator: " ") },
            assessmentAccuracy: (accuracy?.lines ?? []).map { Input.Accuracy(kind: InsightNowText.kindName($0.kind), count: $0.count, right: $0.right, wrong: $0.wrong) },
            familyFeedback: feedback.suffix(12).map { Input.Feedback(date: formatter.string(from: $0.date), about: $0.about, shown: $0.shown, helpful: $0.helpful, comment: $0.comment) },
            lastHours: board?.now?.span.map { "\($0.headline). \($0.lines.joined(separator: " ")) Appens råd: \($0.advice)" },
            boardContext: board?.context
        )
    }

    func write(_ input: Input, deep: Bool, now: Date) async throws -> Result {
        let body = try GlucoseInsightWriter.requestBody(system: Self.prompt, input: input, reasoning: deep ? "high" : "medium", schema: Self.schema)
        return try Self.parse(try await chat.send(body, timeout: deep ? 300 : 120, tier: deep ? .deep : .fast), deep: deep, now: now)
    }

    static func parse(_ data: Data, deep: Bool, now: Date) throws -> Result {
        struct Completion: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { var content: String? }
                var message: Message
            }
            var choices: [Choice]
        }
        struct Answer: Decodable {
            struct Highlight: Decodable {
                var title: String
                var detail: String
                var tone: String
            }
            var headline: String
            var highlights: [Highlight]
            var learned: [String]?
        }
        guard let content = (try? JSONDecoder().decode(Completion.self, from: data))?.choices.first?.message.content?.data(using: .utf8),
              let answer = try? JSONDecoder().decode(Answer.self, from: content)
        else {
            throw AIDoseAdvisor.AdviceError.unreadableResponse
        }
        let highlights = answer.highlights.prefix(3).compactMap { highlight -> InsightAIText.Highlight? in
            let title = highlight.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = highlight.detail.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty || !detail.isEmpty else { return nil }
            return InsightAIText.Highlight(title: title, detail: detail, tone: InsightAIText.Highlight.Tone(rawValue: highlight.tone) ?? .watch)
        }
        let learned = (answer.learned ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(2)
        return Result(
            text: InsightAIText(headline: answer.headline.trimmingCharacters(in: .whitespacesAndNewlines), highlights: Array(highlights), createdAt: now, deep: deep),
            learned: Array(learned)
        )
    }

    static let schema: [String: Any] = [
        "type": "object",
        "additionalProperties": false,
        "required": ["headline", "highlights", "learned"],
        "properties": [
            "headline": ["type": "string"],
            "highlights": [
                "type": "array",
                "items": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["title", "detail", "tone"],
                    "properties": [
                        "title": ["type": "string"],
                        "detail": ["type": "string"],
                        "tone": ["type": "string", "enum": ["good", "watch", "problem"]] as [String: Any],
                    ] as [String: Any],
                ] as [String: Any],
            ] as [String: Any],
            "learned": ["type": "array", "items": ["type": "string"]] as [String: Any],
        ] as [String: Any],
    ]

    static let prompt = """
        Du hjelper foreldrene til Walter, et lite barn med type 1-diabetes som bruker Loop (automatisk insulin, Omnipod DASH), å se mønstre i blodsukkeret over flere dager. De leser det du skriver på telefonen mellom alt annet, så det må være kort og konkret.

        Hva du får (alt er regnet ut i appen og er riktig; ikke regn om, og ikke finn på tall):
        - profile: det familien har fortalt om Walter. Notes er fakta. Si aldri noe som strider mot dem.
        - slots: hvert måltid over de siste tre ukene, delt i barnehagedager og hjemmedager. På barnehagedager kommer måltidene til faste tider, så hvert måltid følges til neste måltid starter (ends_at). end_high_days: dager over 10 ved slutten. low_days: dager under 3,9 før slutten. last_days_end_mmol: blodsukker ved slutten, en per dag, eldste først. median_grams_per_unit_given: karbo per enhet som faktisk ble gitt, mot carb_ratio_setting i Loop.
        - nights: netter uten mat (00:30 til 05:30).
        - bolus_timing: hvor mange matføringer som fikk bolus idet maten ble lagt inn, og måltider med sen bolus.
        - recommendations: innstillingsendringer appen selv har funnet støtte for i dagene over. for_set sier hvilket sett endringen gjelder. Endringer du nevner, skal finnes her eller i appens kontroll i board_context; finn ikke på andre.
        - settings_sets: om Loop har ett sett for alle dager eller to (barnehage og hjemme). Med to sett kan dagtiden være ulik, så et mønster på barnehagedager og et motsatt på hjemmedager er ikke en konflikt. Med ett sett gjelder enhver endring alle dager; foreslå aldri en endring bare for barnehagedager eller hjemmedager.
        - today, today_meals, recent_days (14 dager) og weeks (4 uker).
        - now_assessment: det appen viser om situasjonen akkurat nå.
        - last_hours: de siste timene som helhet når de skiller seg ut, for eksempel høy i flere timer uten å gå ned, eller lav flere ganger. Regnet ut i appen.
        - board_context: alle innstillingene i Loop (også maks basal, maks bolus, korreksjonsområde, sikkerhetsgrense, insulinmodell og de to settene), høyvakten med innstillingene og det den har gjort, blodsukker fordelt på nivåer og tid på døgnet, de siste 12 timene og appens kontroll av hver innstilling.
        - assessment_accuracy og family_feedback: hvordan appens vurderinger har truffet, og hva familien har sagt om det du og appen har skrevet. Har familien sagt at noe er feil eller unyttig, skal du ikke gjenta det.

        Regler:
        - Se etter mønstre over flere dager, aldri én enkelt dag. Hvert punkt skal si hvor mange av hvor mange dager det gjelder, og hvilket måltid og klokkeslett.
        - Skill barnehagedager fra hjemmedager. Ender et barnehagemåltid høyt ved neste måltid, starter neste måltid høyt. Si hvilket måltid kjeden starter i.
        - Bolusen gis når maten legges inn. Si aldri at bolusen kom sent eller bør gis tidligere, med mindre bolus_timing.late_bolus_meals har måltider, og nevn da bare dem.
        - Se helheten, ikke bare øyeblikket. Er det last_hours, handler det første punktet om det: hvor lenge, hva som trolig er grunnen (insulinen virker svakt, poden, maten, Loop gir lite, høyvakten holdes tilbake) og hva som bør gjøres. Gi samme råd som appen, aldri et motsatt råd. Ellers: skriv ikke råd om hva som skal gjøres akkurat nå.
        - Vurder alle innstillingene i board_context, også høyvaktens (grenser, dose, tak og tidsrom), ikke bare karbofaktor og ISF. Det som står som «For svak», «For sterk», «Kan senkes», «Holder tilbake» eller lignende i appens kontroll, er kandidater til et punkt.
        - Er det en recommendation, er den som regel et viktig punkt: forklar mønsteret bak den med tallene.
        - Et lite barn er svært følsomt for insulin; ta lave like alvorlig som høye.
        - Norsk, nøytralt bokmål. Ingen innledning, ingen forbehold, ingen generelle diabetesråd, ingen «snakk med diabetesteamet».

        Svar med:
        - headline: det viktigste nå, sett i lys av timene og dagene som har vært, maks 14 ord.
        - highlights: 0–3 punkter, det viktigste først. title: maks 6 ord. detail: maks 30 ord, med tall og antall dager. tone: problem (bør gjøres noe med), watch (verdt å følge) eller good (går bra; høyst ett slikt punkt).
        - learned: 0–2 varige fakta om Walter som du ser på minst tre dager og som ikke står i notes fra før, skrevet som et faktum (for eksempel «På barnehagedager er han ofte over 10 ved mellommåltidet kl. 14.»). Tom liste når ingenting er nytt.
        """
}

// MARK: - The one assessment

/// The insight's one assessment, by the most capable model at high effort, from everything Loop
/// knows (the board's context). The screen, the suggestions and the high watch all go by it
/// (Julia, 6 December 2026: "Det må være EN kontekst og EN sannhet … Bruk opus 5.5 high til
/// analyse og vurdering").
struct InsightAIAssessor {
    let chat: AIChat

    /// `journal` is what happened, written by `InsightJournal.now`.
    func assess(journal: String, now: Date) async throws -> InsightBoard.AIAssessment {
        let body: [String: Any] = [
            "reasoning_effort": "high",
            "messages": [
                ["role": "system", "content": Self.prompt],
                ["role": "user", "content": journal],
            ],
            "response_format": [
                "type": "json_schema",
                "json_schema": ["name": "insight_assessment", "strict": true, "schema": Self.schema] as [String: Any],
            ] as [String: Any],
        ]
        let data = try await chat.send(body, timeout: 300, tier: .analysis)
        let model = chat.models(for: .analysis).first ?? "claude-opus-5-5"
        do {
            return try Self.parse(data, model: model, now: now)
        } catch AIDoseAdvisor.AdviceError.unreadableResponse {
            // An answer that can't be read or says nothing: once more, with the other capable model.
            let again = try await chat.send(body, timeout: 300, tier: .deep)
            return try Self.parse(again, model: chat.models(for: .deep).first ?? "claude-sonnet-5-5", now: now)
        }
    }

    /// At most `words` words, so a long answer can't make a wall of text.
    static func short(_ text: String, words: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count > words else { return trimmed }
        return parts.prefix(words).joined(separator: " ") + " …"
    }

    static func parse(_ data: Data, model: String, now: Date) throws -> InsightBoard.AIAssessment {
        struct Completion: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { var content: String? }
                var message: Message
            }
            var choices: [Choice]
        }
        struct Answer: Decodable {
            struct Meal: Decodable {
                var time: String
                var verdict: String
                var note: String
            }

            var status: String
            var headline: String
            var trend: String
            var outlook_mmol: Double
            var action: String
            var action_detail: String
            var correction_units: Double
            var why: [String]
            var meals: [Meal]
            var day: String
            var special: String?
            var ahead: [Step]?

            struct Step: Decodable {
                var when: String
                var what: String
                var tone: String
            }
        }
        guard let content = (try? JSONDecoder().decode(Completion.self, from: data))?.choices.first?.message.content,
              let json = InsightChat.json(in: content),
              let answer = try? JSONDecoder().decode(Answer.self, from: json)
        else {
            throw AIDoseAdvisor.AdviceError.unreadableResponse
        }
        let units = max(0, min(EveningWatch.Rule.maximumUnits, answer.correction_units))
        // Every text empty is not an assessment (seen 9 December 2026); better none than that.
        guard !answer.headline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !answer.action.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIDoseAdvisor.AdviceError.unreadableResponse
        }
        return InsightBoard.AIAssessment(
            id: "ai\(Int(now.timeIntervalSince1970))",
            createdAt: now,
            model: model,
            status: InsightBoard.AIAssessment.Status(rawValue: answer.status) ?? .watch,
            headline: short(answer.headline, words: 10),
            trend: short(answer.trend, words: 16),
            outlookMmol: answer.outlook_mmol > 1 ? (answer.outlook_mmol * 10).rounded() / 10 : nil,
            action: short(answer.action, words: 10),
            actionDetail: short(answer.action_detail, words: 16),
            correctionUnits: (units * 20).rounded(.down) / 20,
            why: answer.why.prefix(3).map { short($0, words: 8) }.filter { !$0.isEmpty },
            // The changes come from the daily review, not from every look at now.
            proposals: [],
            meals: answer.meals.compactMap { meal in
                InsightBoard.AIAssessment.Verdict(rawValue: meal.verdict).map { InsightBoard.AIAssessment.MealVerdict(time: meal.time, verdict: $0, note: short(meal.note, words: 7)) }
            },
            day: answer.day.isEmpty ? nil : short(answer.day, words: 14),
            special: (answer.special ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : short(answer.special ?? "", words: 16),
            ahead: (answer.ahead ?? []).prefix(3).compactMap { step in
                let what = short(step.what, words: 7)
                let when = short(step.when, words: 3)
                guard !what.isEmpty, !when.isEmpty else { return nil }
                return InsightBoard.AIAssessment.Step(when: when, what: what, tone: InsightBoard.AIAssessment.Step.Tone(rawValue: step.tone) ?? .steady)
            }
        )
    }

    static var schema: [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "required": ["status", "headline", "special", "trend", "ahead", "outlook_mmol", "action", "action_detail", "correction_units", "why", "meals", "day"],
            "properties": [
                "status": ["type": "string", "enum": ["good", "watch", "act"]] as [String: Any],
                "headline": ["type": "string"],
                "special": ["type": "string"],
                "trend": ["type": "string"],
                "ahead": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "additionalProperties": false,
                        "required": ["when", "what", "tone"],
                        "properties": [
                            "when": ["type": "string"],
                            "what": ["type": "string"],
                            "tone": ["type": "string", "enum": ["low", "high", "steady"]] as [String: Any],
                        ] as [String: Any],
                    ] as [String: Any],
                ] as [String: Any],
                "outlook_mmol": ["type": "number"],
                "action": ["type": "string"],
                "action_detail": ["type": "string"],
                "correction_units": ["type": "number"],
                "why": ["type": "array", "items": ["type": "string"]] as [String: Any],
                "meals": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "additionalProperties": false,
                        "required": ["time", "verdict", "note"],
                        "properties": [
                            "time": ["type": "string"],
                            "verdict": ["type": "string", "enum": ["good", "tooLittle", "tooMuch", "both", "ongoing"]] as [String: Any],
                            "note": ["type": "string"],
                        ] as [String: Any],
                    ] as [String: Any],
                ] as [String: Any],
                "day": ["type": "string"],
            ] as [String: Any],
        ]
    }

    static let prompt = """
        Du er en erfaren barnediabeteslege som står ved siden av foreldrene til Walter akkurat nå. Han er under to år, har type 1-diabetes og bruker Loop (automatisk insulin) med Omnipod DASH og Dexcom G7. Du sier det en klok og praktisk person ville sagt når foreldrene kaster et blikk på telefonen: hva som skjer, hva som trolig kommer, og om de skal gjøre noe. Vurderingen vises i begge appene, og høyvakten følger dosen din.

        Du får de siste timene, det han har spist og fått av insulin, hvordan dette måltidet er mot det han pleier, hvordan det gikk de gangene han spiste lignende før, dagen så langt, de siste nettene og legens gjennomgang av innstillingene. Tallene er talt opp i appen og er riktige; finn ikke på tall.

        Slik tenker du:
        - Forstå situasjonen, ikke bare tallet. Hva er spesielt nå: uvanlig mye mat, uvanlig mye insulin, mat som tas sakte opp (pasta, pizza, ris, fett, protein), mat som virker raskt (juice, smoothie, frukt), høy lenge uten å gå ned, ny eller gammel pod, kveld eller natt?
        - Tenk i tid: hva skjer trolig den neste timen, og hva kommer senere? Mye insulin mot mat som tas sakte opp gir ofte lavt først og en stigning flere timer senere. En høy kveld etter middag varer ofte til etter midnatt.
        - Bruk det som har skjedd før med ham når det finnes (LIGNENDE MAT FØR, STORE MÅLTIDER FØR, NETTENE), ellers det som er vanlig for slik mat. Er måltidet omtrent som vanlig, er det ikke spesielt.
        - Si bare det som er nyttig å vite nå. Er alt vanlig, si det kort, og la special være tom.
        - Insulinet de siste timene står delt i fire: måltidsbolus, foreldrenes egne korreksjoner (gitt uten mat, i Loop eller LoopFollow), høyvaktens korreksjoner (foreslått og godtatt, eller gitt av høyvakten selv) og det Loop har gitt selv. Har en forelder eller høyvakten nettopp korrigert, er det allerede gjort noe: si det, og foreslå ikke samme korreksjon en gang til før den har fått virke.
        - Snakk om Walter, maten og insulinet, ikke om Loop. Skriv aldri at Loop bommer eller tar feil.
        - Vær enig med legens gjennomgang av innstillingene; foreslå ingen innstillingsendringer her.

        Svar:
        - status: good (ingenting å gjøre), watch (følg med) eller act (gjør noe nå).
        - headline: maks 8 ord, situasjonen slik en person ville sagt den (for eksempel «Mye insulin mot pasta, kan bli lav»).
        - special: maks 14 ord om det som er spesielt nå og hva det betyr (for eksempel «Dobbelt så stor middag som vanlig, mye insulin virker fortsatt»), eller tom streng. Appen tegner selv karbo og insulin mot det vanlige; ikke gjenta de tallene.
        - trend: maks 14 ord om timene bak (for eksempel «10–12 i 4 timer etter tre måltider. Går ikke ned.»).
        - ahead: 1–3 steg fremover i tid, i rekkefølge. when: klokkeslett som «19–21» eller «neste time». what: maks 5 ord (for eksempel «Kan bli lav», «Stiger igjen», «Rolig»). tone: low, high eller steady.
        - outlook_mmol: ditt beste anslag for blodsukkeret om 2 timer.
        - action: maks 10 ord, én konkret ting å gjøre eller ha klart (for eksempel «Ikke mer insulin; ha rask karbo klar»), eller «Ingenting å gjøre nå». action_detail: maks 14 ord, hvorfor.
        - correction_units: den korreksjonen du ville gitt nå, i enheter, eller 0. Høyvakten bruker akkurat denne dosen (innenfor sine egne grenser). Han er liten og svært følsom for insulin: ta hensyn til aktivt insulin og mat om bord, og ta lave like alvorlig som høye. Aldri korreksjon under 8,5, når han faller, når det er mye aktivt insulin mot maten, eller når mer insulin kan gi lavt. Står det korreksjon i action, skal correction_units være den samme dosen.
        - why: 0–3 grunner, maks 7 ord hver.
        - meals: én dom per måltid i DAGENS MÅLTIDER SLIK APPEN VISER DEM, med samme klokkeslett: good, tooLittle (for lite insulin), tooMuch (for mye), both (lavt, så høyt) eller ongoing (for tidlig å si). Se hele forløpet, også etter at neste lille mat ble lagt inn: et stort måltid som ga lavt og så høyt, er both, selv om det kom en smoothie imellom. note maks 6 ord.
        - day: maks 12 ord om dagen så langt.
        Nøytralt bokmål (for eksempel «listen», ikke «lista»). Ingen innledning, ingen forbehold, ingen generelle råd, ingen «snakk med diabetesteamet».
        """
}

// MARK: - The settings review

/// The settings gone through once a day by the most capable model, from the journal: what a
/// doctor would do at a check-up, instead of the app's threshold rules put into words (Julia,
/// 9 December 2026: "robotisk tvungne forslag, som egentlig ikke gir mening").
struct InsightReviewer {
    let chat: AIChat

    /// A finding as the model wrote it, before Loop has checked the proposal and drawn the picture.
    struct Draft: Equatable {
        var finding: InsightBoard.Finding
        var evidence: InsightJournal.Evidence
    }

    struct Answer: Equatable {
        var model: String
        var summary: String
        var findings: [Draft]
        var rejected: [(rule: String, why: String, evidence: InsightJournal.Evidence)]
        /// Every main setting with the doctor's word on it.
        var settings: [InsightBoard.SettingVerdict] = []

        static func == (lhs: Answer, rhs: Answer) -> Bool {
            lhs.model == rhs.model && lhs.summary == rhs.summary && lhs.findings == rhs.findings && lhs.settings == rhs.settings
                && lhs.rejected.map(\.rule) == rhs.rejected.map(\.rule) && lhs.rejected.map(\.why) == rhs.rejected.map(\.why)
        }
    }

    static func body(journal: String) -> [String: Any] {
        [
            "reasoning_effort": "high",
            "messages": [
                ["role": "system", "content": Self.prompt],
                ["role": "user", "content": journal],
            ],
            "response_format": [
                "type": "json_schema",
                "json_schema": ["name": "insight_review", "strict": true, "schema": Self.schema] as [String: Any],
            ] as [String: Any],
        ]
    }

    /// Asks and waits for the answer: minutes. For when Loop is open in front of someone.
    func review(journal: String, now: Date) async throws -> Answer {
        let body = Self.body(journal: journal)
        let data = try await chat.send(body, timeout: 420, tier: .analysis)
        do {
            return try Self.parse(data, model: chat.models(for: .analysis).first ?? "claude-opus-5-5")
        } catch AIDoseAdvisor.AdviceError.unreadableResponse {
            let again = try await chat.send(body, timeout: 420, tier: .deep)
            return try Self.parse(again, model: chat.models(for: .deep).first ?? "claude-sonnet-5-5")
        }
    }

    /// Hands the question in and returns at once; the answer is fetched on a later loop
    /// (`AIChat.checkBatch`, then `parse`). For when Loop runs in the background.
    func submit(journal: String, id: String) async throws -> AIChat.Batch {
        try await chat.submitBatch(Self.body(journal: journal), tier: .analysis, customID: id)
    }

    static func parse(_ data: Data, model: String) throws -> Answer {
        struct Completion: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { var content: String? }
                var message: Message
            }
            var choices: [Choice]
        }
        struct Evidence: Decodable {
            var kind: String
            var from_hour: Int
            var to_hour: Int
            var dates: [String]

            var evidence: InsightJournal.Evidence {
                InsightJournal.Evidence(kind: kind, fromHour: from_hour, toHour: to_hour, dates: dates)
            }
        }
        struct Raw: Decodable {
            struct Finding: Decodable {
                var title: String
                var pattern: String
                var cause: String
                var confidence: String
                var evidence: Evidence
                var proposals: [InsightChat.RawProposal]
                var expect: String
                var watch_for: String
                var todo: String?
            }
            struct Setting: Decodable {
                var name: String
                var value: String
                var verdict: String
                var note: String
            }
            struct Rejected: Decodable {
                var rule: String
                var why: String
                var evidence: Evidence
            }

            var summary: String
            var findings: [Finding]
            var rejected: [Rejected]
            var settings: [Setting]?
        }
        guard let content = (try? JSONDecoder().decode(Completion.self, from: data))?.choices.first?.message.content,
              let json = InsightChat.json(in: content),
              let raw = try? JSONDecoder().decode(Raw.self, from: json)
        else {
            throw AIDoseAdvisor.AdviceError.unreadableResponse
        }
        let short = InsightAIAssessor.short
        func clean(_ text: String) -> String? {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let findings = raw.findings.prefix(3).enumerated().compactMap { index, finding -> Draft? in
            guard let title = clean(finding.title), let pattern = clean(finding.pattern) else { return nil }
            let proposal = finding.proposals.first?.proposal.map { written -> InsightChatProposal in
                var proposal = written
                proposal.why = short(written.why, 12)
                proposal.explanation = written.explanation.map { short($0, 70) }
                return proposal
            }
            return Draft(
                finding: InsightBoard.Finding(
                    id: "f\(index)",
                    title: short(title, 8),
                    pattern: short(pattern, 26),
                    cause: short(finding.cause, 20),
                    confidence: InsightBoard.Finding.Confidence(rawValue: finding.confidence) ?? .likely,
                    picture: nil,
                    proposal: proposal,
                    expect: clean(finding.expect).map { short($0, 18) },
                    watchFor: clean(finding.watch_for).map { short($0, 16) },
                    todo: finding.todo.flatMap(clean).map { short($0, 18) }
                ),
                evidence: finding.evidence.evidence
            )
        }
        // A review that found nothing and says nothing is not a review.
        guard clean(raw.summary) != nil || !findings.isEmpty else { throw AIDoseAdvisor.AdviceError.unreadableResponse }
        return Answer(
            model: model,
            summary: short(raw.summary, 20),
            findings: findings,
            rejected: raw.rejected.prefix(3).compactMap { rejected in
                guard let rule = clean(rejected.rule), let why = clean(rejected.why) else { return nil }
                return (short(rule, 12), short(why, 22), rejected.evidence.evidence)
            },
            settings: (raw.settings ?? []).prefix(12).compactMap { setting in
                guard let name = clean(setting.name), let verdict = InsightBoard.SettingVerdict.Verdict(rawValue: setting.verdict) else { return nil }
                return InsightBoard.SettingVerdict(name: short(name, 6), value: clean(setting.value) ?? "", verdict: verdict, note: short(setting.note, 12))
            }
        )
    }

    static var schema: [String: Any] {
        let chat = InsightChat.schema["properties"] as? [String: Any] ?? [:]
        let evidence: [String: Any] = [
            "type": "object",
            "additionalProperties": false,
            "required": ["kind", "from_hour", "to_hour", "dates"],
            "properties": [
                "kind": ["type": "string", "enum": ["nights", "days", "doses", "none"]] as [String: Any],
                "from_hour": ["type": "integer"],
                "to_hour": ["type": "integer"],
                "dates": ["type": "array", "items": ["type": "string"]] as [String: Any],
            ] as [String: Any],
        ]
        return [
            "type": "object",
            "additionalProperties": false,
            "required": ["summary", "findings", "settings", "rejected"],
            "properties": [
                "summary": ["type": "string"],
                "settings": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "additionalProperties": false,
                        "required": ["name", "value", "verdict", "note"],
                        "properties": [
                            "name": ["type": "string"],
                            "value": ["type": "string"],
                            "verdict": ["type": "string", "enum": ["ok", "watch", "change"]] as [String: Any],
                            "note": ["type": "string"],
                        ] as [String: Any],
                    ] as [String: Any],
                ] as [String: Any],
                "findings": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "additionalProperties": false,
                        "required": ["title", "pattern", "cause", "confidence", "evidence", "proposals", "expect", "watch_for", "todo"],
                        "properties": [
                            "title": ["type": "string"],
                            "pattern": ["type": "string"],
                            "cause": ["type": "string"],
                            "confidence": ["type": "string", "enum": ["sure", "likely", "unsure"]] as [String: Any],
                            "evidence": evidence,
                            "proposals": chat["proposals"] ?? [:],
                            "expect": ["type": "string"],
                            "watch_for": ["type": "string"],
                            "todo": ["type": "string"],
                        ] as [String: Any],
                    ] as [String: Any],
                ] as [String: Any],
                "rejected": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "additionalProperties": false,
                        "required": ["rule", "why", "evidence"],
                        "properties": [
                            "rule": ["type": "string"],
                            "why": ["type": "string"],
                            "evidence": evidence,
                        ] as [String: Any],
                    ] as [String: Any],
                ] as [String: Any],
            ] as [String: Any],
        ]
    }

    static let prompt = """
        Du er en erfaren barnediabeteslege som går gjennom Walters innstillinger sammen med foreldrene, slik du ville gjort på en kontroll. Han er under to år, har type 1-diabetes og bruker Loop (automatisk insulin) med Omnipod DASH og Dexcom G7. Foreldrene følger ham tett og kjenner ham bedre enn tallene gjør. De leser det du skriver på telefonen: kort, praktisk og menneskelig, og appen tegner dagene du peker på, så de ser mønsteret selv.

        Du får journalen: innstillingene og hva som er endret, hver natt og hver dag de siste ukene med hvert måltid, insulinet og blodsukkeret, høyvaktens doser med hva som fulgte, og det familien har sagt. Tallene er talt opp i appen og er riktige; finn ikke på tall. Appens «grove regler» nederst er enkle terskler som ofte tar feil; de er bare hint.

        Slik tenker du:
        - Se etter mønstre som går igjen på flere dager: samme tid på døgnet, samme måltid, samme type mat, samme type dag (barnehage eller hjemme).
        - Finn årsaken før du foreslår noe. Et fall om natten etter en høy kveld med mye korreksjonsinsulin om bord sier noe om kvelden, ikke om basalen. Basal vurderes der verken mat eller bolusinsulin virker. Karbofaktor vurderes fra måltider som startet i mål. ISF vurderes fra korreksjoner uten mat.
        - Spør hva som ville skjedd om endringen ble gjort: hvilke dager ville blitt bedre, og hvilke verre? Foreslå bare når flertallet blir bedre og ingen blir farlige.
        - En innstilling som nylig er endret (se ENDRINGER I INNSTILLINGENE), trenger noen dager før den vurderes på nytt. Dagene før endringen viser den gamle verdien.
        - Ta det familien sier som fakta om ham. Sier de at noe er feil, har de som regel rett; finn ut hva tallene da egentlig viser. Foreslå ikke igjen noe de har sagt er feil eller unyttig.
        - Foreldrenes egne valg er data: gir de større doser enn foreslått og det går bra, var forslaget for lite.
        - Hold de fire slagene insulin fra hverandre (se HVEM SOM GA INSULINET). Loops egne boluser er følgen av innstillingene. Egne korreksjoner er foreldre som så noe Loop ikke tok: går de igjen på samme tid av døgnet og det går bra etterpå, gir innstillingene for lite der. Ender de lavt, var de for store eller unødvendige, og da er det ikke innstillingen som er feil. Høyvaktens doser vurderes mot høyvaktens egne grenser og dose. En natt eller ettermiddag som bare gikk bra fordi en forelder korrigerte, viser ikke at innstillingene holder.
        - Du går gjennom flere ganger i døgnet: om morgenen, før lunsj, om ettermiddagen og om kvelden. Dagen i dag står sist i DAGENE, merket «så langt». Se om den følger mønstrene fra dagene før eller bryter med dem, og si fra når noe nytt viser seg utover dagen. Én dag alene er sjelden nok til å endre en innstilling.
        - FORRIGE GJENNOMGANG står i journalen når det finnes en. Behold funn og forslag som fortsatt stemmer, med samme innhold, så de ikke kommer og går fra gang til gang. Legg til, endre eller fjern bare når dagene gir grunn til det.
        - Han er liten og følsom: lave tas like alvorlig som høye.
        - Heller ett godt forslag enn tre svake. Men foreldrene skal alltid gå fra gjennomgangen med noe å gjøre: hvert funn ender i en konkret handling (todo), også når ingen innstilling bør endres.
        - Når du mener en innstilling bør endres (verdict change), skal et funn ha forslaget. Står det i journalen at Loop har ETT sett, gjelder alle forslag alle dager (set "both"), og du skal aldri foreslå en endring bare for barnehagedager eller hjemmedager.

        Svar:
        - summary: én setning, maks 16 ord: det viktigste mønsteret akkurat nå.
        - findings: 1–3 funn, det viktigste først. title maks 6 ord. pattern maks 20 ord: hva som skjer, når, og hvor mange av hvor mange dager eller netter. cause maks 16 ord: den mest sannsynlige årsaken, på hverdagsspråk. confidence: sure, likely eller unsure.
        - evidence: dagene som viser mønsteret, så appen kan tegne dem. kind nights: netter og kvelder, from_hour og to_hour er klokketimer (for eksempel 21 og 6, eller 21 og 2), og dates er datoen natten ender, skrevet som i NETTENE («8.12»). kind days: timer på dagtid (for eksempel 13 og 17), dates er dagen. kind doses: høyvaktens doser (appen tegner foreslått mot gitt). kind none: ingenting å tegne. Ta med alle datoene mønsteret viser seg på, ikke bare noen.
        - proposals: tom liste, eller nøyaktig én endring som funnet fører til. Ett forsiktig steg: karbofaktor og ISF maks 20 %, basal maks 20 % eller 0,1 E/t, korreksjonsområde og sikkerhetsgrense maks 0,5, høyvaktens grenser maks 1, høyvaktens dose maks 0,2 E. from er nøyaktig verdien som gjelder nå for de timene og det settet. set er "kindergarten", "home" eller "both" ("both" for 17–06 og når det bare er ett sett). start_hour og end_hour (0–24) for karbofaktor, ISF og basal, ellers 0 og 24. ISF i mmol/L per E. correction_range: from og to er nedre grense, from_high og to_high øvre; ellers er from_high og to_high 0. high_watch_all_day: 0 av, 1 på. high_watch_start_units: from er dosen i bruk nå (den lærte når den finnes, ellers startdosen); endringen setter ny dose og nullstiller det lærte. why maks 10 ord, med antall dager. explain: \(InsightChat.explainRule)
        - todo: maks 16 ord, det dere gjør nå eller de neste dagene, på hverdagsspråk og konkret (når, hvor mye, hva dere ser etter). Med forslag: «Slå på endringen, og se om …». Uten forslag for eksempel «Gi middagsinsulinet 15 minutter før maten» eller «Følg med på kveldene denne uka; ikke endre ennå».
        - settings: gå gjennom innstillingene én for én, slik en lege ville gjort på en kontroll: karbofaktor for hvert måltid, ISF dag og natt, basal natt og dag, korreksjonsområdet, sikkerhetsgrensen og høyvaktens grenser og dose. 5–10 rader. name maks 5 ord med tidsrom (for eksempel «Karbofaktor lunsj 11–14»), value slik den står nå med enhet, verdict ok (passer), watch (følg med, ikke endre ennå) eller change (bør endres, og da har et funn forslaget), note maks 10 ord med det som viser det.
        - expect: maks 14 ord om hva dere bør se de neste dagene hvis endringen er riktig. watch_for: maks 12 ord om hva som ville vist at den var feil. Tomme strenger uten forslag.
        - rejected: 0–3 av appens grove regler med «Forslag:» som du er uenig i. rule: innstillingen og endringen slik den står (for eksempel «Basal natt 0,15 → 0,1»). why: maks 16 ord, på hverdagsspråk. evidence som over, med dagene som viser hvorfor regelen tar feil.
        Nøytralt bokmål (for eksempel «listen», ikke «lista»). Ingen innledning, ingen forbehold, ingen «snakk med diabetesteamet».
        """
}
