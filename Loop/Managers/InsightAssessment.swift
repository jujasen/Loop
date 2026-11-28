//
//  InsightAssessment.swift
//  Loop
//
//  "Now" in the insight: the situation against the moments most like it in the last four weeks,
//  and what followed with and without a correction. Worked out in code; the AI does not decide it.
//  Each assessment is kept, and three hours on it is checked against what happened, so the family
//  can see how often it was right and say what was wrong (Julia, 28 November 2026: "legg inn en
//  måte å tracke innsikt-vurderingene på slik at vi kan forbedre dem").
//

import Foundation

struct InsightNowAssessment: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable {
        /// Low or heading low: no insulin, the low watch is on it.
        case low
        /// In range: nothing to weigh.
        case inRange
        /// High, and like this before it mostly stayed over 10 without more insulin.
        case correctionHelps
        /// High, and like this before it mostly came down by itself.
        case comesDown
        /// High, and the times before went both ways.
        case mixed
        /// High, and too few times like this to go by.
        case tooFew
    }

    struct Outcome: Codable, Equatable {
        enum Verdict: String, Codable {
            case right
            case wrong
            case unclear
        }

        var after2h: Double?
        var lowest3h: Double?
        var highest3h: Double?
        var correctionUnits: Double
        var carbsGrams: Double
        var verdict: Verdict
    }

    struct Feedback: Codable, Equatable {
        var helpful: Bool
        var comment: String?
        var date: Date
    }

    var id = UUID().uuidString
    var date: Date
    var situation: InsightSituation
    var kind: Kind
    var without: InsightOutcomeGroup?
    var with: InsightOutcomeGroup?
    var loopRecommendedUnits: Double?
    var lowestForecastMmol: Double?
    var outcome: Outcome?
    var feedback: Feedback?

    /// Worth checking afterwards: the kinds that say something about what to do.
    var isTracked: Bool { kind == .correctionHelps || kind == .comesDown || kind == .mixed || kind == .low }
}

/// How the assessments have gone, per kind, over the last two weeks.
struct InsightAccuracy: Codable, Equatable {
    struct Line: Codable, Equatable {
        var kind: InsightNowAssessment.Kind
        var count: Int
        var right: Int
        var wrong: Int
    }

    var lines: [Line]
    var helpful: Int
    var notHelpful: Int
    /// The family's comments, newest last.
    var comments: [String]
}

enum InsightAssessor {
    /// Under this, or forecast under 4, nothing about insulin.
    static let lowMmol = 5.0
    static let minimumSimilar = 4

    static func assess(now loop: LoopNow, moments: [InsightMoment], date: Date, calendar: Calendar = .current) -> InsightNowAssessment? {
        guard let mmol = loop.glucoseMmol, (loop.glucoseMinutesAgo ?? 0) <= 15 else { return nil }
        let situation = InsightSituation(
            mmol: mmol,
            change15: loop.change15MinMmol ?? 0,
            insulinOnBoard: max(0, loop.insulinOnBoardUnits ?? 0),
            carbsOnBoard: max(0, loop.carbsOnBoardGrams ?? 0),
            minuteOfDay: InsightAnalysis.minuteOfDay(date, calendar: calendar)
        )
        var assessment = InsightNowAssessment(date: date, situation: situation, kind: .inRange, loopRecommendedUnits: loop.loopRecommendedBolusUnits, lowestForecastMmol: loop.lowestForecastMmol)

        if mmol < lowMmol || (loop.lowestForecastMmol ?? 99) < 4 || (situation.change15 <= -1 && mmol < 7) {
            assessment.kind = .low
            return assessment
        }
        guard mmol > 10 else { return assessment }

        let similar = InsightMoments.similar(to: situation, in: moments, before: date)
        assessment.without = InsightMoments.group(similar.without, units: false)
        assessment.with = InsightMoments.group(similar.with, units: true)
        guard let without = assessment.without, without.count >= minimumSimilar else {
            assessment.kind = .tooFew
            return assessment
        }
        let highShare = Double(without.over10) / Double(without.count)
        if highShare >= 0.6 {
            assessment.kind = .correctionHelps
        } else if highShare <= 0.25, without.median2h < 9 {
            assessment.kind = .comesDown
        } else {
            assessment.kind = .mixed
        }
        return assessment
    }

    /// What happened in the three hours after, once they are over.
    static func outcome(of assessment: InsightNowAssessment, history: NightscoutHistory, now: Date) -> InsightNowAssessment.Outcome? {
        guard now >= assessment.date.addingTimeInterval(.hours(3)) else { return nil }
        let start = assessment.date
        let readings = history.glucose.filter { $0.date > start && $0.date <= start.addingTimeInterval(.hours(3)) }
        guard readings.count >= 12 else { return nil }
        let after2h = GlucoseInsight.reading(near: start.addingTimeInterval(.hours(2)), in: history.glucose).map(GlucoseInsight.mmol)
        let lowest = readings.map(\.mgdl).min().map(GlucoseInsight.mmol)
        let highest = readings.map(\.mgdl).max().map(GlucoseInsight.mmol)
        let correction = history.treatments.filter { !$0.isAutomatic && $0.date >= start.addingTimeInterval(-.minutes(5)) && $0.date <= start.addingTimeInterval(.minutes(45)) }.compactMap(\.insulin).reduce(0, +)
        let carbs = history.treatments.filter { $0.date >= start && $0.date <= start.addingTimeInterval(.hours(2)) }.compactMap(\.carbs).reduce(0, +)

        let verdict: InsightNowAssessment.Outcome.Verdict
        let ate = carbs >= 5
        let corrected = correction >= 0.05
        switch assessment.kind {
        case .correctionHelps:
            // It said: without more insulin it stays high.
            if (lowest ?? 99) < 3.9 {
                verdict = .wrong
            } else if corrected {
                verdict = (after2h ?? 99) <= 10 ? .right : .unclear
            } else if ate {
                verdict = .unclear
            } else {
                verdict = (after2h ?? 0) > 10 ? .right : .wrong
            }
        case .comesDown:
            // It said: it comes down by itself.
            if corrected || ate {
                verdict = .unclear
            } else {
                verdict = (after2h ?? 99) <= 10 ? .right : .wrong
            }
        case .low:
            verdict = (lowest ?? 0) >= 3.9 ? .right : (ate ? .unclear : .wrong)
        case .mixed, .tooFew, .inRange:
            verdict = .unclear
        }
        return InsightNowAssessment.Outcome(after2h: after2h, lowest3h: lowest, highest3h: highest, correctionUnits: (correction * 100).rounded() / 100, carbsGrams: carbs, verdict: verdict)
    }

    static func accuracy(_ log: [InsightNowAssessment], now: Date) -> InsightAccuracy {
        let recent = log.filter { $0.date >= now.addingTimeInterval(-.hours(24 * 14)) }
        let lines = InsightNowAssessment.Kind.allCases.compactMap { kind -> InsightAccuracy.Line? in
            let ofKind = recent.filter { $0.kind == kind && $0.isTracked }
            guard !ofKind.isEmpty else { return nil }
            return InsightAccuracy.Line(
                kind: kind,
                count: ofKind.count,
                right: ofKind.filter { $0.outcome?.verdict == .right }.count,
                wrong: ofKind.filter { $0.outcome?.verdict == .wrong }.count
            )
        }
        let feedback = recent.compactMap(\.feedback)
        return InsightAccuracy(
            lines: lines,
            helpful: feedback.filter(\.helpful).count,
            notHelpful: feedback.filter { !$0.helpful }.count,
            comments: feedback.compactMap(\.comment).filter { !$0.isEmpty }.suffix(10)
        )
    }

    /// Adds `assessment` to the log when it says something new: another kind than the last one, or
    /// the same an hour later. Keeps two weeks.
    static func logging(_ assessment: InsightNowAssessment, in log: [InsightNowAssessment], now: Date) -> [InsightNowAssessment] {
        var log = log.filter { $0.date >= now.addingTimeInterval(-.hours(24 * 14)) }
        guard assessment.isTracked else { return log }
        if let last = log.last, last.kind == assessment.kind, assessment.date.timeIntervalSince(last.date) < .hours(1) {
            return log
        }
        log.append(assessment)
        return log
    }
}

// MARK: - Words

enum InsightNowText {
    static func mmol(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)))
    }

    static func units(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)))
    }

    static func title(_ assessment: InsightNowAssessment) -> String {
        switch assessment.kind {
        case .low:
            return NSLocalizedString("No insulin now", comment: "Insight now: glucose is low or heading low")
        case .inRange:
            return NSLocalizedString("In range, nothing to do", comment: "Insight now: glucose is in range")
        case .correctionHelps:
            return NSLocalizedString("A correction has helped before", comment: "Insight now: like this before, glucose mostly stayed high without more insulin")
        case .comesDown:
            return NSLocalizedString("Usually comes down by itself", comment: "Insight now: like this before, glucose mostly came down without more insulin")
        case .mixed:
            return NSLocalizedString("Has gone both ways before", comment: "Insight now: like this before, glucose sometimes stayed high and sometimes came down")
        case .tooFew:
            return NSLocalizedString("Few times like this before", comment: "Insight now: too few similar moments to go by")
        }
    }

    static func situation(_ assessment: InsightNowAssessment) -> String {
        let change = assessment.situation.change15
        let trend = change >= 0.3 ? "↑" : change <= -0.3 ? "↓" : "→"
        return String(format: NSLocalizedString("%1$@ %2$@ · %3$@ U on board · %4$@ g carbs on board", comment: "Insight now: the situation (1: glucose)(2: arrow)(3: insulin on board)(4: carbs on board)"),
                      mmol(assessment.situation.mmol), trend, units(assessment.situation.insulinOnBoard), assessment.situation.carbsOnBoard.formatted(.number.precision(.fractionLength(0))))
    }

    /// One line on what the times before show.
    static func detail(_ assessment: InsightNowAssessment) -> String? {
        switch assessment.kind {
        case .low:
            return NSLocalizedString("Glucose is under 5, falling, or Loop forecasts under 4. The low watch follows it.", comment: "Insight now: why no insulin")
        case .inRange:
            return nil
        case .tooFew:
            return String(format: NSLocalizedString("Only %d times like this in the last four weeks. Go by Loop's recommendation and the high watch.", comment: "Insight now: too few similar moments (1: count)"), assessment.without?.count ?? 0)
        case .correctionHelps, .comesDown, .mixed:
            guard let without = assessment.without else { return nil }
            return String(format: NSLocalizedString("Without more insulin: over 10 two hours later %1$d of %2$d times (median %3$@).", comment: "Insight now: what followed similar moments without a correction (1: times over 10)(2: times)(3: median glucose two hours on)"),
                          without.over10, without.count, mmol(without.median2h))
        }
    }

    static func withCorrection(_ assessment: InsightNowAssessment) -> String? {
        guard assessment.kind != .low, assessment.kind != .inRange, let with = assessment.with, with.count >= 2 else { return nil }
        return String(format: NSLocalizedString("With a correction (median %1$@ U): median %2$@ two hours later, under 4 %3$d of %4$d times.", comment: "Insight now: what followed similar moments with a correction (1: units)(2: median glucose)(3: times under 4)(4: times)"),
                      units(with.medianUnits ?? 0), mmol(with.median2h), with.under4, with.count)
    }

    static func loop(_ assessment: InsightNowAssessment) -> String? {
        guard assessment.kind != .low, assessment.kind != .inRange else { return nil }
        if let units = assessment.loopRecommendedUnits, units >= 0.05 {
            return String(format: NSLocalizedString("Loop recommends %@ U now.", comment: "Insight now: Loop's recommended bolus (1: units)"), Self.units(units))
        }
        return NSLocalizedString("Loop recommends no bolus now.", comment: "Insight now: Loop recommends nothing")
    }

    static func kindName(_ kind: InsightNowAssessment.Kind) -> String {
        switch kind {
        case .low: return NSLocalizedString("No insulin (low)", comment: "Insight accuracy: kind of assessment")
        case .inRange: return NSLocalizedString("In range", comment: "Insight accuracy: kind of assessment")
        case .correctionHelps: return NSLocalizedString("Correction helps", comment: "Insight accuracy: kind of assessment")
        case .comesDown: return NSLocalizedString("Comes down by itself", comment: "Insight accuracy: kind of assessment")
        case .mixed: return NSLocalizedString("Both ways", comment: "Insight accuracy: kind of assessment")
        case .tooFew: return NSLocalizedString("Too few", comment: "Insight accuracy: kind of assessment")
        }
    }

    static func verdict(_ verdict: InsightNowAssessment.Outcome.Verdict) -> String {
        switch verdict {
        case .right: return NSLocalizedString("Right", comment: "Insight assessment outcome")
        case .wrong: return NSLocalizedString("Wrong", comment: "Insight assessment outcome")
        case .unclear: return NSLocalizedString("Can't tell", comment: "Insight assessment outcome")
        }
    }
}
