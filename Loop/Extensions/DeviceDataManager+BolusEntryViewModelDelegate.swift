//
//  DeviceDataManager+BolusEntryViewModelDelegate.swift
//  Loop
//
//  Created by Rick Pasetto on 9/29/20.
//  Copyright © 2020 LoopKit Authors. All rights reserved.
//

import HealthKit
import LoopCore
import LoopKit

extension DeviceDataManager: CarbEntryViewModelDelegate {
    var defaultAbsorptionTimes: LoopKit.CarbStore.DefaultAbsorptionTimes {
        return carbStore.defaultAbsorptionTimes
    }

    func recentCarbEntries(completion: @escaping ([StoredCarbEntry]) -> Void) {
        carbStore.getCarbEntries(start: Date().addingTimeInterval(-.hours(3)), end: nil) { result in
            if case .success(let entries) = result {
                completion(entries)
            } else {
                completion([])
            }
        }
    }

    func carbEntries(since start: Date, completion: @escaping ([StoredCarbEntry]) -> Void) {
        carbStore.getCarbEntries(start: start, end: nil) { result in
            if case .success(let entries) = result {
                completion(entries)
            } else {
                completion([])
            }
        }
    }
}

extension DeviceDataManager: BolusEntryViewModelDelegate, ManualDoseViewModelDelegate {
    
    /// Insulin given outside the pump, from «Log Dose». It also goes in the log of doses given by
    /// hand, so the bolus screen and LoopFollow know of it and nobody gives it again.
    func addManuallyEnteredDose(startDate: Date, units: Double, insulinType: InsulinType?) {
        loopManager.addManuallyEnteredDose(startDate: startDate, units: units, insulinType: insulinType)
        ManualDoseLog.shared.logged(units: units, source: .pen, givenAt: startDate)
    }
    
    func withLoopState(do block: @escaping (LoopState) -> Void) {
        loopManager.getLoopState { block($1) }
    }

    func checkForRemoteCommandsNow() {
        servicesManager.checkForRemoteCommandsNow()
    }

    func saveGlucose(sample: NewGlucoseSample) async -> StoredGlucoseSample? {
        return await withCheckedContinuation { continuation in
            loopManager.addGlucoseSamples([sample]) { result in
                switch result {
                case .success(let samples):
                    continuation.resume(returning: samples.first)
                case .failure:
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    func addCarbEntry(_ carbEntry: NewCarbEntry, replacing replacingEntry: StoredCarbEntry?, completion: @escaping (Result<StoredCarbEntry>) -> Void) {
        loopManager.addCarbEntry(carbEntry, replacing: replacingEntry, completion: completion)
    }

    func storeManualBolusDosingDecision(_ bolusDosingDecision: BolusDosingDecision, withDate date: Date) {
        // The bolus that follows may fail; remember what it was for so the banner can say the
        // carbs are already logged and offer to deliver only the insulin again.
        manualBolusRecovery.noteAccompanyingCarbs(grams: bolusDosingDecision.carbEntry?.quantity.doubleValue(for: .gram()))
        loopManager.storeManualBolusDosingDecision(bolusDosingDecision, withDate: date)
    }

    func getGlucoseSamples(start: Date?, end: Date?, completion: @escaping (Swift.Result<[StoredGlucoseSample], Error>) -> Void) {
        glucoseStore.getGlucoseSamples(start: start, end: end, completion: completion)
    }
    
    func insulinOnBoard(at date: Date, completion: @escaping (DoseStoreResult<InsulinValue>) -> Void) {
        doseStore.insulinOnBoard(at: date, completion: completion)
    }
    
    func carbsOnBoard(at date: Date, effectVelocities: [GlucoseEffectVelocity]?, completion: @escaping (CarbStoreResult<CarbValue>) -> Void) {
        carbStore.carbsOnBoard(at: date, effectVelocities: effectVelocities, completion: completion)
    }
    
    func ensureCurrentPumpData(completion: @escaping (Date?) -> Void) {
        pumpManager?.ensureCurrentPumpData(completion: completion)
    }
    
    var mostRecentGlucoseDataDate: Date? {
        return glucoseStore.latestGlucose?.startDate
    }
    
    var mostRecentPumpDataDate: Date? {
        return doseStore.lastAddedPumpData
    }

    var isPumpConfigured: Bool {
        return pumpManager != nil
    }
    
    var preferredGlucoseUnit: HKUnit {
        return displayGlucosePreference.unit
    }
    
    var pumpInsulinType: InsulinType? {
        return pumpManager?.status.insulinType
    }
        
    func insulinActivityDuration(for type: InsulinType?) -> TimeInterval {
        return doseStore.insulinModelProvider.model(for: type).effectDuration
    }

    var settings: LoopSettings {
        return loopManager.settings
    }

    func updateRemoteRecommendation() {
        loopManager.updateRemoteRecommendation()
    }

    func aiDoseLocalHistory(start: Date) async -> AIDoseLocalHistory {
        let samples: [StoredGlucoseSample] = (try? await glucoseStore.getGlucoseSamples(start: start, end: nil)) ?? []
        let carbs: [StoredCarbEntry] = (try? await carbStore.getCarbEntries(start: start, end: nil)) ?? []
        let doses: [DoseEntry] = await withCheckedContinuation { continuation in
            doseStore.getNormalizedDoseEntries(start: start, end: nil) { result in
                if case .success(let doses) = result {
                    continuation.resume(returning: doses)
                } else {
                    continuation.resume(returning: [])
                }
            }
        }
        return AIDoseLocalHistory(glucose: samples, carbEntries: carbs, doses: doses)
    }
}
