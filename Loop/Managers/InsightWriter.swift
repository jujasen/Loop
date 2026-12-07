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
            settingsSets: daySetInUse.map { "To sett i Loop: barnehage og hjemme. 06–17 kan være ulike, 17–06 er like i begge. I bruk nå: \($0 == .kindergarten ? "barnehage" : "hjemme")." },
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
        - settings_sets: når Loop har ett sett innstillinger for barnehagedager og ett for hjemmedager. Da kan dagtiden være ulik, så et mønster på barnehagedager og et motsatt på hjemmedager er ikke lenger en konflikt.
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

    static func input(board: InsightBoard, highWatch: InsightBoard.HighWatch?, decisions: [String], now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "nb_NO")
        formatter.dateFormat = "HH:mm"
        var lines: [String] = []
        lines.append(board.context ?? "")
        if let highWatch {
            lines.append("")
            lines.append("HØYVAKTEN NÅ: modus \(highWatch.mode), \(highWatch.allDay ? "hele døgnet" : "bare i tidsrommet"), følger din vurdering: \(highWatch.followsAI ? "ja" : "nei").\(highWatch.openUnits.map { " Åpent forslag: \($0) E." } ?? "")")
        }
        let todays = board.meals.first?.meals ?? []
        if !todays.isEmpty {
            lines.append("")
            lines.append("DAGENS MÅLTIDER (bruk disse klokkeslettene i meals):")
            lines += todays.map { "- \(formatter.string(from: $0.date)) \($0.name): \($0.amounts). \($0.course)" }
        }
        lines.append("")
        lines.append("BESLUTNINGER OM FORSLAG (ikke foreslå disse igjen):")
        lines.append(decisions.isEmpty ? "Ingen." : decisions.joined(separator: "\n"))
        return lines.joined(separator: "\n")
    }

    func assess(board: InsightBoard, highWatch: InsightBoard.HighWatch?, decisions: [String], now: Date) async throws -> InsightBoard.AIAssessment {
        let body: [String: Any] = [
            "reasoning_effort": "high",
            "messages": [
                ["role": "system", "content": Self.prompt],
                ["role": "user", "content": Self.input(board: board, highWatch: highWatch, decisions: decisions, now: now)],
            ],
            "response_format": [
                "type": "json_schema",
                "json_schema": ["name": "insight_assessment", "strict": true, "schema": Self.schema] as [String: Any],
            ] as [String: Any],
        ]
        let data = try await chat.send(body, timeout: 300, tier: .analysis)
        let model = chat.models(for: .analysis).first ?? "claude-opus-5-5"
        return try Self.parse(data, model: model, now: now)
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
        }
        guard let content = (try? JSONDecoder().decode(Completion.self, from: data))?.choices.first?.message.content,
              let json = InsightChat.json(in: content),
              let answer = try? JSONDecoder().decode(Answer.self, from: json)
        else {
            throw AIDoseAdvisor.AdviceError.unreadableResponse
        }
        let proposals = InsightChat.proposals(fromJSON: content).map { proposal -> InsightChatProposal in
            var proposal = proposal
            proposal.why = short(proposal.why, words: 12)
            proposal.explanation = proposal.explanation.map { short($0, words: 70) }
            return proposal
        }
        let units = max(0, min(EveningWatch.Rule.maximumUnits, answer.correction_units))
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
            proposals: proposals,
            meals: answer.meals.compactMap { meal in
                InsightBoard.AIAssessment.Verdict(rawValue: meal.verdict).map { InsightBoard.AIAssessment.MealVerdict(time: meal.time, verdict: $0, note: short(meal.note, words: 7)) }
            },
            day: answer.day.isEmpty ? nil : short(answer.day, words: 14)
        )
    }

    static var schema: [String: Any] {
        let chat = InsightChat.schema["properties"] as? [String: Any] ?? [:]
        return [
            "type": "object",
            "additionalProperties": false,
            "required": ["status", "headline", "trend", "outlook_mmol", "action", "action_detail", "correction_units", "why", "proposals", "meals", "day"],
            "properties": [
                "status": ["type": "string", "enum": ["good", "watch", "act"]] as [String: Any],
                "headline": ["type": "string"],
                "trend": ["type": "string"],
                "outlook_mmol": ["type": "number"],
                "action": ["type": "string"],
                "action_detail": ["type": "string"],
                "correction_units": ["type": "number"],
                "why": ["type": "array", "items": ["type": "string"]] as [String: Any],
                "proposals": chat["proposals"] ?? [:],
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
        Du er en erfaren barnediabeteslege som følger Walter sammen med foreldrene. Han er under to år, har type 1-diabetes og bruker Loop (automatisk insulin) med Omnipod DASH og Dexcom G7. Du lager ÉN vurdering som hele appen viser, både på Walters telefon og på foreldrenes (LoopFollow), og som høyvakten følger. Foreldrene leser den mellom alt annet: kort, praktisk og menneskelig, som en lege som gir råd.

        Du får alt Loop vet: innstillingene, høyvakten, blodsukkeret over dager og timer, måltider, insulin, appens målinger av hver innstilling og familiens fakta. Tallene er riktige; regn ikke om dem, og finn ikke på tall.

        Regler:
        - Se helheten: de siste timene og dagene, ikke bare akkurat nå. Har han ligget høyt i timer uten å gå ned, si hvorfor (maten, insulinen virker svakt, poden, for lite insulin) og hva som bør gjøres.
        - Snakk om Walter, maten og insulinen, ikke om Loop. Skriv aldri at Loop bommer, tar feil eller har feil prognose; det vet foreldrene.
        - Kort: headline maks 8 ord. trend maks 14 ord, om timene bak (for eksempel «10–12 i 4 timer etter tre måltider. Går ikke ned.»). action maks 8 ord, én konkret handling eller «Ingenting å gjøre nå». action_detail maks 14 ord, hvorfor. why: 0–3 grunner, maks 7 ord hver. day maks 12 ord om dagen så langt. Ingen innledning, ingen forbehold, ingen generelle råd, ingen «snakk med diabetesteamet».
        - status: good (ingenting å gjøre), watch (følg med), act (gjør noe nå).
        - outlook_mmol: ditt beste anslag for blodsukkeret om 2 timer.
        - correction_units: den korreksjonen du ville gitt nå, i enheter, eller 0. Høyvakten bruker akkurat denne dosen (innenfor sine egne grenser). Han er liten og svært følsom for insulin: ta hensyn til aktivt insulin og mat om bord, og ta lave like alvorlig som høye. Aldri korreksjon under 8,5, når han faller, eller når mer insulin kan gi lavt. Står det korreksjon i action, skal correction_units være den samme dosen.
        - proposals: 0–3 innstillingsendringer som er klare til å aktiveres, bare når mønsteret er sett på mange dager. Vurder alle innstillingene, også høyvaktens (for eksempel high_watch_all_day når han ofte er høy lenge utenfor tidsrommet). Ett forsiktig steg: karbofaktor og ISF maks 20 %, basal maks 20 % eller 0,1 E/t, korreksjonsområde og sikkerhetsgrense maks 0,5, høyvaktens grenser maks 1, dose maks 0,2 E. from er nøyaktig verdien som gjelder nå for de timene og det settet. set er "kindergarten", "home" eller "both" ("both" for 17–06 og når det bare er ett sett). start_hour og end_hour (0–24) for karbofaktor, ISF og basal, ellers 0 og 24. ISF i mmol/L per E. correction_range: from og to er nedre grense, from_high og to_high øvre; ellers er from_high og to_high 0. high_watch_all_day: 0 av, 1 på. why maks 10 ord, med antall dager (for eksempel «Høy etter mellommåltid 9 av 14 dager»). explain: \(InsightChat.explainRule) Foreslå aldri noe som står under BESLUTNINGER.
        - meals: én dom per måltid i DAGENS MÅLTIDER, med samme klokkeslett: good, tooLittle (for lite insulin), tooMuch (for mye), both (lavt, så høyt) eller ongoing (for tidlig å si). note maks 6 ord.
        - Nøytralt bokmål (for eksempel «listen», ikke «lista»).
        """
}
