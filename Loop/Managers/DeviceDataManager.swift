//
//  DeviceDataManager.swift
//  Naterade
//
//  Created by Nathan Racklyeft on 8/30/15.
//  Copyright © 2015 Nathan Racklyeft. All rights reserved.
//

import BackgroundTasks
import HealthKit
import LoopKit
import LoopKitUI
import LoopCore
import LoopTestingKit
import UserNotifications
import Combine

final class DeviceDataManager {

    private let queue = DispatchQueue(label: "com.loopkit.DeviceManagerQueue", qos: .utility)
    
    private let log = DiagnosticLog(category: "DeviceDataManager")

    let pluginManager: PluginManager
    weak var alertManager: AlertManager!
    let bluetoothProvider: BluetoothProvider
    weak var onboardingManager: OnboardingManager?

    /// Outcome of the most recent manual bolus, surfaced as a banner on the status screen.
    let manualBolusRecovery = ManualBolusRecovery()

    /// When Loop last sent an automatic bolus, and how long the pump said it takes. The pump can be
    /// busy with it for a while after the pump manager stops reporting it (`deliverBolus`).
    private let lastAutomaticBolus = Locked<(start: Date, duration: TimeInterval)?>(nil)

    /// Remember the launch date of the app for diagnostic reporting
    private let launchDate = Date()

    /// The last error recorded by a device manager
    /// Should be accessed only on the main queue
    private(set) var lastError: (date: Date, error: Error)?

    private var deviceLog: PersistentDeviceLog

    // MARK: - App-level responsibilities

    private var alertPresenter: AlertPresenter
    
    private var deliveryUncertaintyAlertManager: DeliveryUncertaintyAlertManager?
    
    @Published var cgmHasValidSensorSession: Bool

    private var cgmDeviceModel: String?

    @Published var pumpIsAllowingAutomation: Bool

    private var lastCGMLoopTrigger: Date = .distantPast

    private let automaticDosingStatus: AutomaticDosingStatus

    var closedLoopDisallowedLocalizedDescription: String? {
        if !cgmHasValidSensorSession {
            return NSLocalizedString("Closed Loop requires an active CGM Sensor Session", comment: "The description text for the looping enabled switch cell when closed loop is not allowed because the sensor is inactive")
        } else if !pumpIsAllowingAutomation {
            return NSLocalizedString("Your pump is delivering a manual temporary basal rate.", comment: "The description text for the looping enabled switch cell when closed loop is not allowed because the pump is delivering a manual temp basal.")
        } else {
            return nil
        }
    }

    lazy private var cancellables = Set<AnyCancellable>()
    
    lazy var allowedInsulinTypes: [InsulinType] = {
        var allowed = InsulinType.allCases
        if !FeatureFlags.fiaspInsulinModelEnabled {
            allowed.remove(.fiasp)
        }
        if !FeatureFlags.lyumjevInsulinModelEnabled {
            allowed.remove(.lyumjev)
        }
        if !FeatureFlags.afrezzaInsulinModelEnabled {
            allowed.remove(.afrezza)
        }

        for insulinType in InsulinType.allCases {
            if !insulinType.pumpAdministerable {
                allowed.remove(insulinType)
            }
        }

        return allowed
    }()

    private var cgmStalenessMonitor: CGMStalenessMonitor

    private var displayGlucoseUnitObservers = WeakSynchronizedSet<DisplayGlucoseUnitObserver>()

    public private(set) var displayGlucosePreference: DisplayGlucosePreference
    
    var deviceWhitelist = DeviceWhitelist()

    // MARK: - CGM

    var cgmManager: CGMManager? {
        didSet {
            dispatchPrecondition(condition: .onQueue(.main))
            setupCGM()

            if cgmManager?.pluginIdentifier != oldValue?.pluginIdentifier {
                if let cgmManager = cgmManager {
                    analyticsServicesManager.cgmWasAdded(identifier: cgmManager.pluginIdentifier)
                } else {
                    analyticsServicesManager.cgmWasRemoved()
                }
            }

            NotificationCenter.default.post(name: .CGMManagerChanged, object: self, userInfo: nil)
            rawCGMManager = cgmManager?.rawValue
            UserDefaults.appGroup?.clearLegacyCGMManagerRawValue()
        }
    }

    @PersistedProperty(key: "CGMManagerState")
    var rawCGMManager: CGMManager.RawValue?

    // MARK: - Pump

    var pumpManager: PumpManagerUI? {
        didSet {
            dispatchPrecondition(condition: .onQueue(.main))

            // If the current CGMManager is a PumpManager, we clear it out.
            if cgmManager is PumpManagerUI {
                cgmManager = nil
            }

            if pumpManager?.pluginIdentifier != oldValue?.pluginIdentifier {
                if let pumpManager = pumpManager {
                    analyticsServicesManager.pumpWasAdded(identifier: pumpManager.pluginIdentifier)
                } else {
                    analyticsServicesManager.pumpWasRemoved()
                }
            }

            setupPump()

            NotificationCenter.default.post(name: .PumpManagerChanged, object: self, userInfo: nil)

            rawPumpManager = pumpManager?.rawValue
            UserDefaults.appGroup?.clearLegacyPumpManagerRawValue()
        }
    }

    @PersistedProperty(key: "PumpManagerState")
    var rawPumpManager: PumpManager.RawValue?

    
    var doseEnactor = DoseEnactor()
    
    // MARK: Stores
    let healthStore: HKHealthStore
    
    let carbStore: CarbStore
    
    let doseStore: DoseStore
    
    let glucoseStore: GlucoseStore

    let cgmEventStore: CgmEventStore

    private let cacheStore: PersistenceController

    let dosingDecisionStore: DosingDecisionStore
    
    /// All the HealthKit types to be read by stores
    private var readTypes: Set<HKSampleType> {
        var readTypes: Set<HKSampleType> = []

        if FeatureFlags.observeHealthKitCarbSamplesFromOtherApps {
            readTypes.insert(HealthKitSampleStore.carbType)
        }
        if FeatureFlags.observeHealthKitDoseSamplesFromOtherApps {
            readTypes.insert(HealthKitSampleStore.insulinQuantityType)
        }
        if FeatureFlags.observeHealthKitGlucoseSamplesFromOtherApps {
            readTypes.insert(HealthKitSampleStore.glucoseType)
        }

        readTypes.insert(HKObjectType.categoryType(forIdentifier: HKCategoryTypeIdentifier.sleepAnalysis)!)

        return readTypes
    }
    
    /// All the HealthKit types to be shared by stores
    private var shareTypes: Set<HKSampleType> {
        return Set([
            HealthKitSampleStore.glucoseType,
            HealthKitSampleStore.carbType,
            HealthKitSampleStore.insulinQuantityType,
        ])
    }

    var sleepDataAuthorizationRequired: Bool {
        return healthStore.authorizationStatus(for: HKObjectType.categoryType(forIdentifier: HKCategoryTypeIdentifier.sleepAnalysis)!) == .notDetermined
    }
    
    var sleepDataSharingDenied: Bool {
        return healthStore.authorizationStatus(for: HKObjectType.categoryType(forIdentifier: HKCategoryTypeIdentifier.sleepAnalysis)!) == .sharingDenied
    }

    /// True if any stores require HealthKit authorization
    var authorizationRequired: Bool {
        return healthStore.authorizationStatus(for: HealthKitSampleStore.glucoseType) == .notDetermined ||
               healthStore.authorizationStatus(for: HealthKitSampleStore.carbType) == .notDetermined ||
               healthStore.authorizationStatus(for: HealthKitSampleStore.insulinQuantityType) == .notDetermined ||
               sleepDataAuthorizationRequired
    }

    private(set) var statefulPluginManager: StatefulPluginManager!
    
    // MARK: Services

    private(set) var servicesManager: ServicesManager!

    var analyticsServicesManager: AnalyticsServicesManager

    var settingsManager: SettingsManager

    var remoteDataServicesManager: RemoteDataServicesManager { return servicesManager.remoteDataServicesManager }

    var criticalEventLogExportManager: CriticalEventLogExportManager!

    var crashRecoveryManager: CrashRecoveryManager

    private(set) var pumpManagerHUDProvider: HUDProvider?

    private var trustedTimeChecker: TrustedTimeChecker

    // MARK: - WatchKit

    private var watchManager: WatchDataManager!

    // MARK: - Status Extension

    private var statusExtensionManager: ExtensionDataManager!

    // MARK: - Initialization

    private(set) var loopManager: LoopDataManager!

    /// Raises insulin needs after meals heavy in fat and protein once glucose turns up, right before a loop.
    private(set) var fatProteinBoost: FatProteinBoostManager!
    /// Alerts when glucose keeps rising although the insulin given should have brought it down.
    private(set) var pumpDelivery: PumpDeliveryAlertManager!

    init(pluginManager: PluginManager,
         alertManager: AlertManager,
         settingsManager: SettingsManager,
         loggingServicesManager: LoggingServicesManager,
         analyticsServicesManager: AnalyticsServicesManager,
         bluetoothProvider: BluetoothProvider,
         alertPresenter: AlertPresenter,
         automaticDosingStatus: AutomaticDosingStatus,
         cacheStore: PersistenceController,
         localCacheDuration: TimeInterval,
         overrideHistory: TemporaryScheduleOverrideHistory,
         trustedTimeChecker: TrustedTimeChecker)
    {

        let fileManager = FileManager.default
        let documentsDirectory = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        let deviceLogDirectory = documentsDirectory.appendingPathComponent("DeviceLog")
        if !fileManager.fileExists(atPath: deviceLogDirectory.path) {
            do {
                try fileManager.createDirectory(at: deviceLogDirectory, withIntermediateDirectories: false)
            } catch let error {
                preconditionFailure("Could not create DeviceLog directory: \(error)")
            }
        }
        deviceLog = PersistentDeviceLog(storageFile: deviceLogDirectory.appendingPathComponent("Storage.sqlite"), maxEntryAge: localCacheDuration)

        self.pluginManager = pluginManager
        self.alertManager = alertManager
        self.bluetoothProvider = bluetoothProvider
        self.alertPresenter = alertPresenter
        
        self.healthStore = HKHealthStore()
        self.cacheStore = cacheStore
        self.settingsManager = settingsManager

        let absorptionTimes = LoopCoreConstants.defaultCarbAbsorptionTimes
        let sensitivitySchedule = settingsManager.latestSettings.insulinSensitivitySchedule

        let carbHealthStore = HealthKitSampleStore(
            healthStore: healthStore,
            observeHealthKitSamplesFromOtherApps: FeatureFlags.observeHealthKitCarbSamplesFromOtherApps, // At some point we should let the user decide which apps they would like to import from.
            type: HealthKitSampleStore.carbType,
            observationStart: Date().addingTimeInterval(-absorptionTimes.slow * 2)
        )
        
        self.carbStore = CarbStore(
            healthKitSampleStore: carbHealthStore,
            cacheStore: cacheStore,
            cacheLength: localCacheDuration,
            defaultAbsorptionTimes: absorptionTimes,
            carbRatioSchedule: settingsManager.latestSettings.carbRatioSchedule,
            insulinSensitivitySchedule: sensitivitySchedule,
            overrideHistory: overrideHistory,
            carbAbsorptionModel: FeatureFlags.nonlinearCarbModelEnabled ? .nonlinear : .linear,
            provenanceIdentifier: HKSource.default().bundleIdentifier
        )

        let insulinModelProvider: InsulinModelProvider
        if FeatureFlags.adultChildInsulinModelSelectionEnabled {
            insulinModelProvider = PresetInsulinModelProvider(defaultRapidActingModel: settingsManager.latestSettings.defaultRapidActingModel?.presetForRapidActingInsulin)
        } else {
            insulinModelProvider = PresetInsulinModelProvider(defaultRapidActingModel: nil)
        }

        self.analyticsServicesManager = analyticsServicesManager

        let insulinHealthStore = HealthKitSampleStore(
            healthStore: healthStore,
            observeHealthKitSamplesFromOtherApps: FeatureFlags.observeHealthKitDoseSamplesFromOtherApps,
            type: HealthKitSampleStore.insulinQuantityType,
            observationStart: Date().addingTimeInterval(-absorptionTimes.slow * 2)
        )

        self.doseStore = DoseStore(
            healthKitSampleStore: insulinHealthStore,
            cacheStore: cacheStore,
            cacheLength: localCacheDuration,
            insulinModelProvider: insulinModelProvider,
            longestEffectDuration: ExponentialInsulinModelPreset.rapidActingAdult.effectDuration,
            basalProfile: settingsManager.latestSettings.basalRateSchedule,
            insulinSensitivitySchedule: sensitivitySchedule,
            overrideHistory: overrideHistory,
            lastPumpEventsReconciliation: nil, // PumpManager is nil at this point. Will update this via addPumpEvents below
            provenanceIdentifier: HKSource.default().bundleIdentifier
        )

        let glucoseHealthStore = HealthKitSampleStore(
            healthStore: healthStore,
            observeHealthKitSamplesFromOtherApps:  FeatureFlags.observeHealthKitGlucoseSamplesFromOtherApps,
            type: HealthKitSampleStore.glucoseType,
            observationStart: Date().addingTimeInterval(-.hours(24))
        )
        
        self.glucoseStore = GlucoseStore(
            healthKitSampleStore: glucoseHealthStore,
            cacheStore: cacheStore,
            cacheLength: localCacheDuration,
            provenanceIdentifier: HKSource.default().bundleIdentifier
        )
        
        cgmStalenessMonitor = CGMStalenessMonitor()
        cgmStalenessMonitor.delegate = glucoseStore

        cgmEventStore = CgmEventStore(cacheStore: cacheStore, cacheLength: localCacheDuration)

        dosingDecisionStore = DosingDecisionStore(store: cacheStore, expireAfter: localCacheDuration)
        
        cgmHasValidSensorSession = false
        pumpIsAllowingAutomation = true
        self.automaticDosingStatus = automaticDosingStatus

        // HealthStorePreferredGlucoseUnitDidChange will be notified once the user completes the health access form. Set to .milligramsPerDeciliter until then
        displayGlucosePreference = DisplayGlucosePreference(displayGlucoseUnit: .milligramsPerDeciliter)

        self.trustedTimeChecker = trustedTimeChecker

        crashRecoveryManager = CrashRecoveryManager(alertIssuer: alertManager)
        alertManager.addAlertResponder(managerIdentifier: crashRecoveryManager.managerIdentifier, alertResponder: crashRecoveryManager)

        if let pumpManagerRawValue = rawPumpManager ?? UserDefaults.appGroup?.legacyPumpManagerRawValue {
            pumpManager = pumpManagerFromRawValue(pumpManagerRawValue)
            // Update lastPumpEventsReconciliation on DoseStore
            if let lastSync = pumpManager?.lastSync {
                doseStore.addPumpEvents([], lastReconciliation: lastSync) { _ in }
            }
            if let status = pumpManager?.status {
                updatePumpIsAllowingAutomation(status: status)
            }
        } else {
            pumpManager = nil
        }

        if let cgmManagerRawValue = rawCGMManager ?? UserDefaults.appGroup?.legacyCGMManagerRawValue {
            cgmManager = cgmManagerFromRawValue(cgmManagerRawValue)

            // Handle case of PumpManager providing CGM
            if cgmManager == nil && pumpManagerTypeFromRawValue(cgmManagerRawValue) != nil {
                cgmManager = pumpManager as? CGMManager
            }
        }

        //TODO The instantiation of these non-device related managers should be moved to LoopAppManager, and then LoopAppManager can wire up the connections between them.
        statusExtensionManager = ExtensionDataManager(deviceDataManager: self, automaticDosingStatus: automaticDosingStatus)

        loopManager = LoopDataManager(
            lastLoopCompleted: ExtensionDataManager.lastLoopCompleted,
            basalDeliveryState: pumpManager?.status.basalDeliveryState,
            settings: settingsManager.loopSettings,
            overrideHistory: overrideHistory,
            analyticsServicesManager: analyticsServicesManager,
            localCacheDuration: localCacheDuration,
            doseStore: doseStore,
            glucoseStore: glucoseStore,
            carbStore: carbStore,
            dosingDecisionStore: dosingDecisionStore,
            latestStoredSettingsProvider: settingsManager,
            pumpInsulinType: pumpManager?.status.insulinType,
            automaticDosingStatus: automaticDosingStatus,
            trustedTimeOffset: { trustedTimeChecker.detectedSystemTimeOffset }
        )
        cacheStore.delegate = loopManager
        loopManager.presetActivationObservers.append(alertManager)
        loopManager.presetActivationObservers.append(analyticsServicesManager)

        let carbStore = self.carbStore
        let glucoseStore = self.glucoseStore
        let loopManager = self.loopManager!
        fatProteinBoost = FatProteinBoostManager(
            fetchCarbEntries: { start, completion in
                carbStore.getCarbEntries(start: start, end: nil) { result in
                    switch result {
                    case .success(let entries): completion(.success(entries))
                    case .failure(let error): completion(.failure(error))
                    }
                }
            },
            fetchGlucose: { start, completion in
                glucoseStore.getGlucoseSamples(start: start, end: nil, completion: completion)
            },
            currentOverride: { loopManager.settings.scheduleOverride },
            enactOverride: { override in
                loopManager.mutateSettings { settings in settings.scheduleOverride = override }
            },
            glucoseUnit: { [weak self] in self?.displayGlucosePreference.unit ?? .millimolesPerLiter }
        )
        FatProteinBoostManager.current = fatProteinBoost
        Self.removeSplitBolusLeftovers()
        MealWatchLeftovers.remove()
        let doseStore = self.doseStore
        pumpDelivery = PumpDeliveryAlertManager(
            fetchGlucose: { start, end, completion in
                glucoseStore.getGlucoseSamples(start: start, end: end, completion: completion)
            },
            fetchDoses: { start, end, completion in
                doseStore.getNormalizedDoseEntries(start: start, end: end) { result in
                    switch result {
                    case .success(let doses): completion(.success(doses))
                    case .failure(let error): completion(.failure(error))
                    }
                }
            },
            fetchCarbs: { start, end, completion in
                carbStore.getCarbEntries(start: start, end: end) { result in
                    switch result {
                    case .success(let entries): completion(.success(entries))
                    case .failure(let error): completion(.failure(error))
                    }
                }
            },
            sensitivity: { carbStore.insulinSensitivityScheduleApplyingOverrideHistory ?? loopManager.settings.insulinSensitivitySchedule },
            carbRatio: { carbStore.carbRatioScheduleApplyingOverrideHistory ?? loopManager.settings.carbRatioSchedule },
            insulinModel: { doseStore.insulinModelProvider.model(for: loopManager.pumpInsulinType) },
            defaultAbsorption: { carbStore.defaultAbsorptionTimes.medium },
            glucoseUnit: { [weak self] in self?.displayGlucosePreference.unit ?? .millimolesPerLiter },
            alertIssuer: alertManager
        )
        PumpDeliveryAlertManager.current = pumpDelivery
        pumpDelivery.start()
        Task { @MainActor in
            GlucoseInsightManager.shared.start(
                settings: { loopManager.settings },
                apply: { [weak self] change in
                    guard let self else { throw GlucoseInsightActivationError.unavailable }
                    await SettingsHistoryManager.shared.expect(.insight)
                    try await self.servicesManager.applyTherapySettings(change)
                }
            )
            SettingsHistoryManager.shared.start(
                current: { loopManager.settings },
                apply: { [weak self] change in
                    guard let self else { throw GlucoseInsightActivationError.unavailable }
                    try await self.servicesManager.applyHistoryChange(change)
                }
            )
            DayProfileManager.shared.onChange = { GlucoseInsightManager.shared.shareDayProfiles() }
            DayProfileManager.shared.onEnabledChange = { GlucoseInsightManager.shared.updateProfile(GlucoseInsightManager.shared.profile) }
            DayProfileManager.shared.start(
                settings: { loopManager.settings },
                apply: { [weak self] change in
                    guard let self else { throw GlucoseInsightActivationError.unavailable }
                    await SettingsHistoryManager.shared.expect(.daySwitch)
                    try await self.servicesManager.applyTherapySettings(change)
                },
                weekdays: { GlucoseInsightManager.shared.profile.kindergartenWeekdays }
            )
        }
        LoopNow.provider = { [weak self] in await self?.loopNow() }
        ManualDoseLogNightscout.start()
        Task { @MainActor in
            EveningWatchManager.shared.start(.init(
                input: { [weak self] now in await self?.eveningWatchInput(now: now) },
                deliver: { [weak self] units in
                    guard let self else { throw CancellationError() }
                    try await self.enactBolus(units: units, activationType: .manualNoRecommendation, source: .eveningWatch, knownDosesUntil: nil)
                }
            ))
            LowWatchManager.shared.start(input: { [weak self] now in await self?.lowWatchInput(now: now) })
            CareAlertManager.shared.start(
                input: { [weak self] now in await self?.careAlertInput(now: now) },
                glucoseUnit: { [weak self] in self?.displayGlucosePreference.unit ?? .millimolesPerLiter }
            )
            PodExpiryManager.shared.start(
                pump: { [weak self] in self?.pumpManager },
                confirmed: { [weak self] alertIdentifier in
                    guard let self, let pumpManager = self.pumpManager else { return }
                    self.alertManager?.recordAcknowledgedWithDevice(identifier: Alert.Identifier(managerIdentifier: pumpManager.pluginIdentifier, alertIdentifier: alertIdentifier))
                },
                changed: { CareAlertManager.shared.podChanged() }
            )
        }

        watchManager = WatchDataManager(deviceManager: self, healthStore: healthStore)

        let remoteDataServicesManager = RemoteDataServicesManager(
            alertStore: alertManager.alertStore,
            carbStore: carbStore,
            doseStore: doseStore,
            dosingDecisionStore: dosingDecisionStore,
            glucoseStore: glucoseStore,
            cgmEventStore: cgmEventStore,
            settingsStore: settingsManager.settingsStore,
            overrideHistory: overrideHistory,
            insulinDeliveryStore: doseStore.insulinDeliveryStore
        )

        settingsManager.remoteDataServicesManager = remoteDataServicesManager
        
        servicesManager = ServicesManager(
            pluginManager: pluginManager,
            alertManager: alertManager,
            analyticsServicesManager: analyticsServicesManager,
            loggingServicesManager: loggingServicesManager,
            remoteDataServicesManager: remoteDataServicesManager,
            settingsManager: settingsManager,
            servicesManagerDelegate: loopManager,
            servicesManagerDosingDelegate: self
        )
        
        statefulPluginManager = StatefulPluginManager(pluginManager: pluginManager, servicesManager: servicesManager)
        
        let criticalEventLogs: [CriticalEventLog] = [settingsManager.settingsStore, glucoseStore, carbStore, dosingDecisionStore, doseStore, deviceLog, alertManager.alertStore]
        criticalEventLogExportManager = CriticalEventLogExportManager(logs: criticalEventLogs,
                                                                      directory: FileManager.default.exportsDirectoryURL,
                                                                      historicalDuration: Bundle.main.localCacheDuration)

        loopManager.delegate = self

        alertManager.alertStore.delegate = self
        carbStore.delegate = self
        doseStore.delegate = self
        dosingDecisionStore.delegate = self
        glucoseStore.delegate = self
        cgmEventStore.delegate = self
        doseStore.insulinDeliveryStore.delegate = self
        remoteDataServicesManager.delegate = self
        
        setupPump()
        setupCGM()
                
        cgmStalenessMonitor.$cgmDataIsStale
            .combineLatest($cgmHasValidSensorSession)
            .map { $0 == false || $1 }
            .combineLatest($pumpIsAllowingAutomation)
            .map { $0 && $1 }
            .receive(on: RunLoop.main)
            .removeDuplicates()
            .assign(to: \.automaticDosingStatus.isAutomaticDosingAllowed, on: self)
            .store(in: &cancellables)

        NotificationCenter.default.addObserver(forName: .HealthStorePreferredGlucoseUnitDidChange, object: healthStore, queue: nil) { [weak self] _ in
            guard let self else {
                return
            }

            Task { @MainActor in
                if let unit = await self.healthStore.cachedPreferredUnits(for: .bloodGlucose) {
                    self.displayGlucosePreference.unitDidChange(to: unit)
                    self.notifyObserversOfDisplayGlucoseUnitChange(to: unit)
                }
            }
        }
    }

    var availablePumpManagers: [PumpManagerDescriptor] {
        var pumpManagers = pluginManager.availablePumpManagers + availableStaticPumpManagers
        
        pumpManagers = pumpManagers.filter({ pumpManager in
            guard !deviceWhitelist.pumpDevices.isEmpty else {
                return true
            }
            
            return deviceWhitelist.pumpDevices.contains(pumpManager.identifier)
        })
        
        return pumpManagers
    }

    func setupPumpManager(withIdentifier identifier: String, initialSettings settings: PumpManagerSetupSettings, prefersToSkipUserInteraction: Bool) -> Swift.Result<SetupUIResult<PumpManagerViewController, PumpManager>, Error> {
        switch setupPumpManagerUI(withIdentifier: identifier, initialSettings: settings, prefersToSkipUserInteraction: prefersToSkipUserInteraction) {
        case .failure(let error):
            return .failure(error)
        case .success(let success):
            switch success {
            case .userInteractionRequired(let viewController):
                return .success(.userInteractionRequired(viewController))
            case .createdAndOnboarded(let pumpManagerUI):
                return .success(.createdAndOnboarded(pumpManagerUI))
            }
        }
    }

    struct UnknownPumpManagerIdentifierError: Error {}

    func setupPumpManagerUI(withIdentifier identifier: String, initialSettings settings: PumpManagerSetupSettings, prefersToSkipUserInteraction: Bool = false) -> Swift.Result<SetupUIResult<PumpManagerViewController, PumpManagerUI>, Error> {
        guard let pumpManagerUIType = pumpManagerTypeByIdentifier(identifier) else {
            return .failure(UnknownPumpManagerIdentifierError())
        }

        let result = pumpManagerUIType.setupViewController(initialSettings: settings, bluetoothProvider: bluetoothProvider, colorPalette: .default, allowDebugFeatures: FeatureFlags.allowDebugFeatures, prefersToSkipUserInteraction: prefersToSkipUserInteraction, allowedInsulinTypes: allowedInsulinTypes)
        
        if case .createdAndOnboarded(let pumpManagerUI) = result {
            pumpManagerOnboarding(didCreatePumpManager: pumpManagerUI)
            pumpManagerOnboarding(didOnboardPumpManager: pumpManagerUI)
        }

        return .success(result)
    }
    
    public func saveUpdatedBasalRateSchedule(_ basalRateSchedule: BasalRateSchedule) {
        var therapySettings = self.loopManager.therapySettings
        therapySettings.basalRateSchedule = basalRateSchedule
        self.saveCompletion(therapySettings: therapySettings)
    }

    public func pumpManagerTypeByIdentifier(_ identifier: String) -> PumpManagerUI.Type? {
        return pluginManager.getPumpManagerTypeByIdentifier(identifier) ?? staticPumpManagersByIdentifier[identifier]
    }

    private func pumpManagerTypeFromRawValue(_ rawValue: [String: Any]) -> PumpManager.Type? {
        guard let managerIdentifier = rawValue["managerIdentifier"] as? String else {
            return nil
        }

        if let pumpManager = pumpManagerTypeByIdentifier(managerIdentifier) {
            return pumpManager
        }

        /// The pumpManager was not found for managerIdentifier. If this was for an "Omnipod" (OmniKit) or
        /// "Omnipod-DASH" (OmniBLE), have the universal "Omni" pumpManager (OmnipodKit) handle instead.
        let OmniStr = "Omni"
        if managerIdentifier.hasPrefix(OmniStr) {
            return pumpManagerTypeByIdentifier(OmniStr)
        }

        return nil
    }

    func pumpManagerFromRawValue(_ rawValue: [String: Any]) -> PumpManagerUI? {
        guard let rawState = rawValue["state"] as? PumpManager.RawStateValue,
            let Manager = pumpManagerTypeFromRawValue(rawValue)
            else {
                return nil
        }

        return Manager.init(rawState: rawState) as? PumpManagerUI
    }
    
    /// What Loop knows right now, for the AI texts about the moment (see `LoopNow`).
    func loopNow() async -> LoopNow? {
        let now = Date()
        let glucose: [StoredGlucoseSample] = await withCheckedContinuation { continuation in
            glucoseStore.getGlucoseSamples(start: now.addingTimeInterval(.minutes(-70)), end: nil) { result in
                continuation.resume(returning: (try? result.get()) ?? [])
            }
        }
        let settings = loopManager.settings
        var activeOverride: String?
        if let override = settings.preMealOverride ?? settings.scheduleOverride, override.isActive(at: now) {
            switch override.context {
            case .preset(let preset): activeOverride = "\(preset.symbol) \(preset.name)"
            case .preMeal: activeOverride = "Pre-meal"
            case .legacyWorkout: activeOverride = "Workout"
            case .custom: activeOverride = "Custom"
            }
            if let scale = override.settings.insulinNeedsScaleFactor {
                activeOverride? += " \(Int((scale * 100).rounded())) % insulinbehov"
            }
        }
        let overrideName = activeOverride
        return await withCheckedContinuation { continuation in
            loopManager.getLoopState { _, state in
                let recommended = try? state.recommendBolus(consideringPotentialCarbEntry: nil, replacingCarbEntry: nil, considerPositiveVelocityAndRC: true)
                continuation.resume(returning: LoopNow.make(
                    now: now,
                    glucose: glucose,
                    insulinOnBoard: state.insulinOnBoard?.value,
                    carbsOnBoard: state.carbsOnBoard?.quantity.doubleValue(for: .gram()),
                    forecast: state.predictedGlucoseIncludingPendingInsulin ?? state.predictedGlucose ?? [],
                    recommendedBolus: recommended?.amount,
                    activeOverride: overrideName
                ))
            }
        }
    }

    /// What the care alerts look at: two hours of readings from the sensor, when Loop last
    /// completed a loop, and what the pump delivery check last found.
    func careAlertInput(now: Date) async -> CareAlerts.Input? {
        let glucose: [StoredGlucoseSample] = await withCheckedContinuation { continuation in
            glucoseStore.getGlucoseSamples(start: now.addingTimeInterval(-2 * 3600), end: nil) { result in
                continuation.resume(returning: (try? result.get()) ?? [])
            }
        }
        let pump = pumpDelivery?.latestCheck
        let pumpChecked = pump.map { now.timeIntervalSince($0.date) <= .minutes(20) } ?? false
        return CareAlerts.Input(
            readings: glucose
                .filter { !$0.wasUserEntered && !$0.isDisplayOnly }
                .sorted { $0.startDate < $1.startDate }
                .map { CareAlerts.Reading(date: $0.startDate, mgdl: $0.quantity.doubleValue(for: .milligramsPerDeciliter)) },
            lastLoop: loopManager.lastLoopCompleted,
            pumpFailure: pumpChecked ? pump?.finding : nil,
            pumpChecked: pumpChecked
        )
    }

    /// What the low watch looks at: the last hour of glucose, the carbs entered in the last two
    /// hours, and Loop's insulin on board and lowest forecast within 20 minutes and an hour.
    func lowWatchInput(now: Date) async -> LowWatch.Input? {
        let glucose: [StoredGlucoseSample] = await withCheckedContinuation { continuation in
            glucoseStore.getGlucoseSamples(start: now.addingTimeInterval(-3600), end: nil) { result in
                continuation.resume(returning: (try? result.get()) ?? [])
            }
        }
        let carbs = (try? await carbStore.getCarbEntries(start: now.addingTimeInterval(-3 * 3600), end: now.addingTimeInterval(2 * 3600))) ?? []
        let loop: (iob: Double?, lowest20: Double?, lowest60: Double?) = await withCheckedContinuation { continuation in
            loopManager.getLoopState { _, state in
                let forecast = (state.predictedGlucoseIncludingPendingInsulin ?? state.predictedGlucose ?? [])
                    .filter { $0.startDate > now }
                func lowest(within minutes: Double) -> Double? {
                    forecast.filter { $0.startDate <= now.addingTimeInterval(minutes * 60) }
                        .map { $0.quantity.doubleValue(for: .millimolesPerLiter) }
                        .min()
                }
                continuation.resume(returning: (state.insulinOnBoard?.value, lowest(within: 20), lowest(within: 60)))
            }
        }
        return LowWatch.Input(
            glucose: glucose
                .filter { !$0.wasUserEntered && !$0.isDisplayOnly }
                .sorted { $0.startDate < $1.startDate }
                .map { EveningWatch.Reading(date: $0.startDate, mmol: $0.quantity.doubleValue(for: .millimolesPerLiter)) },
            carbs: carbs
                .map { LowWatch.Carbs(date: $0.startDate, grams: $0.quantity.doubleValue(for: .gram()), entered: $0.userCreatedDate ?? $0.startDate) }
                .sorted { $0.entered < $1.entered },
            iob: loop.iob,
            lowest20: loop.lowest20,
            lowest60: loop.lowest60
        )
    }

    /// What the evening watch looks at: glucose, boluses and carbs from the stores, and from the
    /// loop the insulin on board, its forecast and whether a dose can be given now.
    func eveningWatchInput(now: Date) async -> EveningWatch.Input? {
        let glucose: [StoredGlucoseSample] = await withCheckedContinuation { continuation in
            glucoseStore.getGlucoseSamples(start: now.addingTimeInterval(-4.5 * 3600), end: nil) { result in
                continuation.resume(returning: (try? result.get()) ?? [])
            }
        }
        let doses: [DoseEntry] = await withCheckedContinuation { continuation in
            doseStore.getNormalizedDoseEntries(start: now.addingTimeInterval(-6 * 3600), end: nil) { result in
                if case .success(let entries) = result {
                    continuation.resume(returning: entries)
                } else {
                    continuation.resume(returning: [])
                }
            }
        }
        let carbs = (try? await carbStore.getCarbEntries(start: now.addingTimeInterval(-6 * 3600), end: now.addingTimeInterval(2 * 3600))) ?? []
        let settings = loopManager.settings
        var insulinNeeds = 1.0
        if let override = settings.scheduleOverride, override.isActive(at: now), let scale = override.settings.insulinNeedsScaleFactor {
            insulinNeeds = scale
        }
        let status = pumpManager?.status
        var bolusing = false
        if let state = status?.bolusState, state != .noBolus {
            bolusing = true
        }
        let canDose = automaticDosingStatus.automaticDosingEnabled && status != nil && !(status?.basalDeliveryState?.isSuspended ?? true) && !bolusing
        let loop: (iob: Double?, lowest: Double?) = await withCheckedContinuation { continuation in
            loopManager.getLoopState { _, state in
                let forecast = (state.predictedGlucoseIncludingPendingInsulin ?? state.predictedGlucose ?? [])
                    .filter { $0.startDate > now && $0.startDate <= now.addingTimeInterval(3 * 3600) }
                    .map { $0.quantity.doubleValue(for: .millimolesPerLiter) }
                continuation.resume(returning: (state.insulinOnBoard?.value, forecast.min()))
            }
        }
        return EveningWatch.Input(
            glucose: glucose
                .filter { !$0.wasUserEntered && !$0.isDisplayOnly }
                .sorted { $0.startDate < $1.startDate }
                .map { EveningWatch.Reading(date: $0.startDate, mmol: $0.quantity.doubleValue(for: .millimolesPerLiter)) },
            manualBoluses: doses
                .filter { $0.type == .bolus && !($0.automatic ?? false) }
                .map { EveningWatch.Dose(date: $0.startDate, units: $0.deliveredUnits ?? $0.programmedUnits) }
                .sorted { $0.date < $1.date },
            carbs: carbs
                .map { EveningWatch.Carbs(date: $0.startDate, grams: $0.quantity.doubleValue(for: .gram())) }
                .sorted { $0.date < $1.date },
            iob: loop.iob,
            lowestForecast: loop.lowest,
            maximumBolus: settings.maximumBolus,
            canDose: canDose,
            reducedInsulin: insulinNeeds < 1,
            insulinNeeds: max(insulinNeeds, 1),
            ai: await MainActor.run { GlucoseInsightManager.shared.highWatchAdvice },
            aiCanAnswer: await MainActor.run { GlucoseInsightManager.shared.canAssess },
            aiFailedAt: await MainActor.run { GlucoseInsightManager.shared.assessmentFailedAt }
        )
    }

    /// Split bolus was taken out of the app: drop its reminders and stored plans, once.
    private static func removeSplitBolusLeftovers() {
        let defaults = UserDefaults.standard
        let keys = ["com.loopkit.Loop.splitBolusPlans", "com.loopkit.Loop.splitBolusSettings", "com.loopkit.Loop.splitBolusCalibration", "com.loopkit.Loop.splitBolusTreatments"]
        guard keys.contains(where: { defaults.object(forKey: $0) != nil }) else { return }
        keys.forEach(defaults.removeObject(forKey:))
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            center.removePendingNotificationRequests(withIdentifiers: requests.map(\.identifier).filter { $0.hasPrefix("splitBolus.") })
        }
        center.getDeliveredNotifications { notifications in
            center.removeDeliveredNotifications(withIdentifiers: notifications.map(\.request.identifier).filter { $0.hasPrefix("splitBolus.") })
        }
    }

    private func checkPumpDataAndLoop() {
        guard !crashRecoveryManager.pendingCrashRecovery else {
            self.log.default("Loop paused pending crash recovery acknowledgement.")
            return
        }

        self.log.default("Asserting current pump data")
        guard let pumpManager = pumpManager else {
            // Run loop, even if pump is missing, to ensure stored dosing decision
            fatProteinBoost.runDue {
                self.loopManager.loop()
            }
            return
        }

        pumpManager.ensureCurrentPumpData() { (lastSync) in
            self.fatProteinBoost.runDue {
                self.loopManager.loop()
            }
        }
    }

    private func processCGMReadingResult(_ manager: CGMManager, readingResult: CGMReadingResult, completion: @escaping () -> Void) {
        switch readingResult {
        case .newData(let values):
            loopManager.addGlucoseSamples(values) { result in
                if case .success(let samples) = result {
                    self.analyticsServicesManager.didStoreGlucose(samples)
                }
                if !values.isEmpty {
                    DispatchQueue.main.async {
                        self.cgmStalenessMonitor.cgmGlucoseSamplesAvailable(values)
                    }
                }
                completion()
            }
        case .unreliableData:
            loopManager.receivedUnreliableCGMReading()
            completion()
        case .noData:
            completion()
        case .error(let error):
            self.setLastError(error: error)
            completion()
        }
        updatePumpManagerBLEHeartbeatPreference()
    }

    var availableCGMManagers: [CGMManagerDescriptor] {
        var availableCGMManagers = pluginManager.availableCGMManagers + availableStaticCGMManagers
        if let pumpManagerAsCGMManager = pumpManager as? CGMManager {
            availableCGMManagers.append(CGMManagerDescriptor(identifier: pumpManagerAsCGMManager.pluginIdentifier, localizedTitle: pumpManagerAsCGMManager.localizedTitle))
        }
        
        availableCGMManagers = availableCGMManagers.filter({ cgmManager in
            guard !deviceWhitelist.cgmDevices.isEmpty else {
                return true
            }
            
            return deviceWhitelist.cgmDevices.contains(cgmManager.identifier)
        })

        return availableCGMManagers
    }

    func setupCGMManager(withIdentifier identifier: String, prefersToSkipUserInteraction: Bool = false) -> Swift.Result<SetupUIResult<CGMManagerViewController, CGMManager>, Error> {
        if let cgmManager = setupCGMManagerFromPumpManager(withIdentifier: identifier) {
            return .success(.createdAndOnboarded(cgmManager))
        }

        switch setupCGMManagerUI(withIdentifier: identifier, prefersToSkipUserInteraction: prefersToSkipUserInteraction) {
        case .failure(let error):
            return .failure(error)
        case .success(let success):
            switch success {
            case .userInteractionRequired(let viewController):
                return .success(.userInteractionRequired(viewController))
            case .createdAndOnboarded(let cgmManagerUI):
                return .success(.createdAndOnboarded(cgmManagerUI))
            }
        }
    }

    struct UnknownCGMManagerIdentifierError: Error {}

    fileprivate func setupCGMManagerUI(withIdentifier identifier: String, prefersToSkipUserInteraction: Bool) -> Swift.Result<SetupUIResult<CGMManagerViewController, CGMManagerUI>, Error> {
        guard let cgmManagerUIType = cgmManagerTypeByIdentifier(identifier) else {
            return .failure(UnknownCGMManagerIdentifierError())
        }

        let result = cgmManagerUIType.setupViewController(bluetoothProvider: bluetoothProvider, displayGlucosePreference: displayGlucosePreference, colorPalette: .default, allowDebugFeatures: FeatureFlags.allowDebugFeatures, prefersToSkipUserInteraction: prefersToSkipUserInteraction)
        if case .createdAndOnboarded(let cgmManagerUI) = result {
            cgmManagerOnboarding(didCreateCGMManager: cgmManagerUI)
            cgmManagerOnboarding(didOnboardCGMManager: cgmManagerUI)
        }

        return .success(result)
    }

    public func cgmManagerTypeByIdentifier(_ identifier: String) -> CGMManagerUI.Type? {
        return pluginManager.getCGMManagerTypeByIdentifier(identifier) ?? staticCGMManagersByIdentifier[identifier] as? CGMManagerUI.Type
    }
    
    public func setupCGMManagerFromPumpManager(withIdentifier identifier: String) -> CGMManager? {
        guard identifier == pumpManager?.pluginIdentifier, let cgmManager = pumpManager as? CGMManager else {
            return nil
        }

        // We have a pump that is a CGM!
        self.cgmManager = cgmManager
        return cgmManager
    }
    
    private func cgmManagerTypeFromRawValue(_ rawValue: [String: Any]) -> CGMManager.Type? {
        guard let managerIdentifier = rawValue["managerIdentifier"] as? String else {
            return nil
        }

        return cgmManagerTypeByIdentifier(managerIdentifier)
    }

    func cgmManagerFromRawValue(_ rawValue: [String: Any]) -> CGMManagerUI? {
        guard let rawState = rawValue["state"] as? CGMManager.RawStateValue,
            let Manager = cgmManagerTypeFromRawValue(rawValue)
            else {
                return nil
        }

        return Manager.init(rawState: rawState) as? CGMManagerUI
    }
    
    func checkDeliveryUncertaintyState() {
        if let pumpManager = pumpManager, pumpManager.status.deliveryIsUncertain {
            DispatchQueue.main.async {
                self.deliveryUncertaintyAlertManager?.showAlert()
            }
        }
    }

    func getHealthStoreAuthorization(_ completion: @escaping (HKAuthorizationRequestStatus) -> Void) {
        healthStore.getRequestStatusForAuthorization(toShare: shareTypes, read: readTypes) { (authorizationRequestStatus, _) in
            completion(authorizationRequestStatus)
        }
    }
    
    // Get HealthKit authorization for all of the stores
    func authorizeHealthStore(_ completion: @escaping (HKAuthorizationRequestStatus) -> Void) {
        // Authorize all types at once for simplicity
        healthStore.requestAuthorization(toShare: shareTypes, read: readTypes) { (success, error) in
            if success {
                // Call the individual authorization methods to trigger query creation
                self.carbStore.hkSampleStore?.authorizationIsDetermined()
                self.doseStore.hkSampleStore?.authorizationIsDetermined()
                self.glucoseStore.hkSampleStore?.authorizationIsDetermined()
            }

            self.getHealthStoreAuthorization(completion)
        }
    }
}

private extension DeviceDataManager {
    func setupCGM() {
        dispatchPrecondition(condition: .onQueue(.main))

        cgmManager?.cgmManagerDelegate = self
        cgmManager?.delegateQueue = queue
        reportPluginInitializationComplete()

        glucoseStore.managedDataInterval = cgmManager?.managedDataInterval
        glucoseStore.healthKitStorageDelay = cgmManager.map{ type(of: $0).healthKitStorageDelay } ?? 0

        updatePumpManagerBLEHeartbeatPreference()
        if let cgmManager = cgmManager {
            alertManager?.addAlertResponder(managerIdentifier: cgmManager.pluginIdentifier,
                                            alertResponder: cgmManager)
            alertManager?.addAlertSoundVendor(managerIdentifier: cgmManager.pluginIdentifier,
                                              soundVendor: cgmManager)            
            cgmHasValidSensorSession = cgmManager.cgmManagerStatus.hasValidSensorSession

            analyticsServicesManager.identifyCGMType(cgmManager.pluginIdentifier)
            cgmDeviceModel = cgmManager.cgmManagerStatus.device?.model
            analyticsServicesManager.identifyCGMModel(cgmDeviceModel)
        }

        if let cgmManagerUI = cgmManager as? CGMManagerUI {
            addDisplayGlucoseUnitObserver(cgmManagerUI)
        }
    }

    func setupPump() {
        dispatchPrecondition(condition: .onQueue(.main))

        pumpManager?.pumpManagerDelegate = self
        pumpManager?.delegateQueue = queue
        reportPluginInitializationComplete()

        doseStore.device = pumpManager?.status.device
        pumpManagerHUDProvider = pumpManager?.hudProvider(bluetoothProvider: bluetoothProvider, colorPalette: .default, allowedInsulinTypes: allowedInsulinTypes)

        // Proliferate PumpModel preferences to DoseStore
        if let pumpRecordsBasalProfileStartEvents = pumpManager?.pumpRecordsBasalProfileStartEvents {
            doseStore.pumpRecordsBasalProfileStartEvents = pumpRecordsBasalProfileStartEvents
        }
        if let pumpManager = pumpManager {
            alertManager?.addAlertResponder(managerIdentifier: pumpManager.pluginIdentifier,
                                                  alertResponder: pumpManager)
            alertManager?.addAlertSoundVendor(managerIdentifier: pumpManager.pluginIdentifier,
                                                    soundVendor: pumpManager)
            
            deliveryUncertaintyAlertManager = DeliveryUncertaintyAlertManager(pumpManager: pumpManager, alertPresenter: alertPresenter)

            analyticsServicesManager.identifyPumpType(pumpManager.pluginIdentifier)
            analyticsServicesManager.identifyPumpModel(pumpManager.status.device.model)

            updatePumpManagerBLEHeartbeatPreference()
        }
    }

    func setLastError(error: Error) {
        DispatchQueue.main.async {
            self.lastError = (date: Date(), error: error)
        }
    }
}

// MARK: - Plugins
extension DeviceDataManager {
    func reportPluginInitializationComplete() {
        let allActivePlugins = self.allActivePlugins
        
        for plugin in servicesManager.activeServices {
            plugin.initializationComplete(for: allActivePlugins)
        }
        
        for plugin in statefulPluginManager.activeStatefulPlugins {
            plugin.initializationComplete(for: allActivePlugins)
        }
        
        for plugin in availableSupports {
            plugin.initializationComplete(for: allActivePlugins)
        }
        
        cgmManager?.initializationComplete(for: allActivePlugins)
        pumpManager?.initializationComplete(for: allActivePlugins)
    }
    
    var allActivePlugins: [Pluggable] {
        var allActivePlugins: [Pluggable] = servicesManager.activeServices
        
        for plugin in statefulPluginManager.activeStatefulPlugins {
            if !allActivePlugins.contains(where: { $0.pluginIdentifier == plugin.pluginIdentifier }) {
                allActivePlugins.append(plugin)
            }
        }
        
        for plugin in availableSupports {
            if !allActivePlugins.contains(where: { $0.pluginIdentifier == plugin.pluginIdentifier }) {
                allActivePlugins.append(plugin)
            }
        }
        
        if let cgmManager = cgmManager {
            if !allActivePlugins.contains(where: { $0.pluginIdentifier == cgmManager.pluginIdentifier }) {
                allActivePlugins.append(cgmManager)
            }
        }
        
        if let pumpManager = pumpManager {
            if !allActivePlugins.contains(where: { $0.pluginIdentifier == pumpManager.pluginIdentifier }) {
                allActivePlugins.append(pumpManager)
            }
        }
        
        return allActivePlugins
    }
}

/// Tracks the outcome of a manual bolus so the app can still say what happened after the bolus
/// screen has closed, and can deliver just the insulin again when the meal's carbs are already in.
///
/// This exists because a failed pod command used to surface only as a notification, seconds after
/// the bolus screen had already reported success. That reads as "the meal did not go in", so
/// people entered the meal a second time — doubling both the carbs and the next recommendation.
final class ManualBolusRecovery: ObservableObject {
    enum Outcome {
        /// The command is on its way to the pump.
        case delivering
        /// The pump was unreachable or refused. The insulin was definitely not delivered, so
        /// asking for it again is safe.
        case notDelivered(reason: String?)
        /// Loop cannot tell whether the pod delivered. Asking again could double the dose.
        case uncertain
    }

    struct Attempt {
        var units: Double
        /// Carbs saved together with this bolus, so the banner can say they are already logged.
        var carbGrams: Double?
        var startedAt: Date
        var outcome: Outcome
        /// Kept so a retry is recorded exactly the way the first attempt was.
        var activationType: BolusActivationType

        var isRetryable: Bool {
            if case .notDelivered = outcome { return true }
            return false
        }
    }

    @Published private(set) var attempt: Attempt?

    private var pendingCarbGrams: Double?

    /// Called with the carbs of the dosing decision just before the bolus is requested.
    func noteAccompanyingCarbs(grams: Double?) {
        onMain { self.pendingCarbGrams = grams }
    }

    func began(units: Double, activationType: BolusActivationType, at date: Date = Date()) {
        onMain {
            self.attempt = Attempt(units: units, carbGrams: self.pendingCarbGrams, startedAt: date, outcome: .delivering, activationType: activationType)
            self.pendingCarbGrams = nil
        }
    }

    func succeeded() {
        onMain { self.attempt = nil }
    }

    func failed(_ error: PumpManagerError) {
        onMain {
            guard var attempt = self.attempt else { return }
            switch error {
            case .uncertainDelivery:
                attempt.outcome = .uncertain
            default:
                let reason = [error.failureReason, error.recoverySuggestion].compactMap({ $0 }).joined(separator: " ")
                attempt.outcome = .notDelivered(reason: reason.isEmpty ? nil : reason)
            }
            self.attempt = attempt
        }
    }

    /// Clears the banner without delivering anything.
    func dismiss() {
        onMain { self.attempt = nil }
    }

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }
}

// MARK: - Client API
extension DeviceDataManager {
    func enactBolus(units: Double, activationType: BolusActivationType, completion: @escaping (_ error: Error?) -> Void = { _ in }) {
        enactBolus(units: units, activationType: activationType, source: .phone, knownDosesUntil: nil, completion: completion)
    }

    /// - Parameters:
    ///   - source: Who gives it, for the log of doses given by hand (`ManualDoseLog`).
    ///   - knownDosesUntil: For a remote bolus: its sender had seen every dose given by hand up to
    ///     this time. With a later dose in the log nothing is sent to the pump and the completion
    ///     gets `RemoteBolusStopped`.
    func enactBolus(units: Double, activationType: BolusActivationType, source: ManualDose.Source, knownDosesUntil: Date?, completion: @escaping (_ error: Error?) -> Void = { _ in }) {
        guard let pumpManager = pumpManager else {
            completion(LoopError.configurationError(.pumpManager))
            return
        }

        if activationType.isAutomatic {
            let duration = pumpManager.estimatedDuration(toBolus: units)
            lastAutomaticBolus.mutate { $0 = (start: Date(), duration: duration) }
        }

        var loggedDose: String?
        if !activationType.isAutomatic {
            do {
                loggedDose = try ManualDoseLog.shared.began(units: units, source: source, knownDosesUntil: knownDosesUntil)
            } catch {
                log.default("Bolus of %{public}@ U from %{public}@ stopped: %{public}@", String(units), source.rawValue, error.localizedDescription)
                completion(error)
                return
            }
            manualBolusRecovery.began(units: units, activationType: activationType)
        }

        self.loopManager.addRequestedBolus(DoseEntry(type: .bolus, startDate: Date(), value: units, unit: .units, isMutable: true)) {
            pumpManager.enactBolus(units: units, activationType: activationType) { (error) in
                if let loggedDose {
                    ManualDoseLog.shared.finished(loggedDose, error: error)
                }
                if let error = error {
                    self.log.error("%{public}@", String(describing: error))
                    if !activationType.isAutomatic {
                        self.manualBolusRecovery.failed(error)
                    }
                    switch error {
                    case .uncertainDelivery:
                        // Do not generate notification on uncertain delivery error
                        break
                    default:
                        // Do not generate notifications for automatic boluses that fail.
                        if !activationType.isAutomatic {
                            NotificationManager.sendBolusFailureNotification(for: error, units: units, at: Date(), activationType: activationType)
                        }
                    }
                    
                    self.loopManager.bolusRequestFailed(error) {
                        completion(error)
                    }
                } else {
                    if !activationType.isAutomatic {
                        self.manualBolusRecovery.succeeded()
                    }
                    self.loopManager.bolusConfirmed() {
                        completion(nil)
                    }
                }
            }
            // Trigger forecast/recommendation update for remote clients
            self.loopManager.updateRemoteRecommendation()
        }
    }
    
    /// Requests the same bolus again after a failure that definitely delivered nothing. The carb
    /// entry was already saved, so this deliberately touches only the insulin.
    func retryManualBolus() {
        guard let attempt = manualBolusRecovery.attempt, attempt.isRetryable else { return }
        manualBolusRecovery.noteAccompanyingCarbs(grams: attempt.carbGrams)
        enactBolus(units: attempt.units, activationType: attempt.activationType)
    }

    func enactBolus(units: Double, activationType: BolusActivationType) async throws {
        try await enactBolus(units: units, activationType: activationType, source: .phone, knownDosesUntil: nil)
    }

    func enactBolus(units: Double, activationType: BolusActivationType, source: ManualDose.Source, knownDosesUntil: Date?) async throws {
        return try await withCheckedThrowingContinuation { continuation in
            enactBolus(units: units, activationType: activationType, source: source, knownDosesUntil: knownDosesUntil) { error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                continuation.resume()
            }
        }
    }

    var pumpManagerStatus: PumpManagerStatus? {
        return pumpManager?.status
    }

    var cgmManagerStatus: CGMManagerStatus? {
        return cgmManager?.cgmManagerStatus
    }

    func glucoseDisplay(for glucose: GlucoseSampleValue?) -> GlucoseDisplayable? {
        guard let glucose = glucose else {
            return cgmManager?.glucoseDisplay
        }
        
        guard FeatureFlags.cgmManagerCategorizeManualGlucoseRangeEnabled else {
            // Using Dexcom default glucose thresholds to categorize a glucose range
            let urgentLowGlucoseThreshold = HKQuantity(unit: .milligramsPerDeciliter, doubleValue: 55)
            let lowGlucoseThreshold = HKQuantity(unit: .milligramsPerDeciliter, doubleValue: 80)
            let highGlucoseThreshold = HKQuantity(unit: .milligramsPerDeciliter, doubleValue: 200)
            
            let glucoseRangeCategory: GlucoseRangeCategory
            switch glucose.quantity {
            case ...urgentLowGlucoseThreshold:
                glucoseRangeCategory = .urgentLow
            case urgentLowGlucoseThreshold..<lowGlucoseThreshold:
                glucoseRangeCategory = .low
            case lowGlucoseThreshold..<highGlucoseThreshold:
                glucoseRangeCategory = .normal
            default:
                glucoseRangeCategory = .high
            }
            
            if glucose.wasUserEntered {
                return ManualGlucoseDisplay(glucoseRangeCategory: glucoseRangeCategory)
            } else {
                var glucoseDisplay = GlucoseDisplay(cgmManager?.glucoseDisplay)
                glucoseDisplay?.glucoseRangeCategory = glucoseRangeCategory
                return glucoseDisplay
            }
        }
        
        if glucose.wasUserEntered {
            // the CGM manager needs to determine the glucose range category for a manual glucose based on its managed glucose thresholds
            let glucoseRangeCategory = (cgmManager as? CGMManagerUI)?.glucoseRangeCategory(for: glucose)
            return ManualGlucoseDisplay(glucoseRangeCategory: glucoseRangeCategory)
        } else {
            return cgmManager?.glucoseDisplay
        }
    }

    func didBecomeActive() {
        updatePumpManagerBLEHeartbeatPreference()
    }

    func updatePumpManagerBLEHeartbeatPreference() {
        guard pumpManagerMustProvideBLEHeartbeat else {
            pumpManager?.setBLEHeartbeatRequest(nil)
            return
        }
        // Tell the pump when the last CGM reading landed and how often readings are expected, so it can
        // schedule its next heartbeat to arrive just after the next reading is due (the pump adds its own
        // buffer for the remote CGM value to be fetched and stored).
        let request = PumpHeartbeatRequest(
            lastCGMReadingDate: glucoseStore.latestGlucose?.startDate,
            expectedCGMReadingInterval: cgmManager?.expectedGlucoseSampleInterval ?? .minutes(5))
        pumpManager?.setBLEHeartbeatRequest(request)
    }
}

// MARK: - DeviceManagerDelegate
extension DeviceDataManager: DeviceManagerDelegate {

    func deviceManager(_ manager: DeviceManager, logEventForDeviceIdentifier deviceIdentifier: String?, type: DeviceLogEntryType, message: String, completion: ((Error?) -> Void)?) {
        deviceLog.log(managerIdentifier: manager.pluginIdentifier, deviceIdentifier: deviceIdentifier, type: type, message: message, completion: completion)
    }

    func deviceManager(_ manager: DeviceManager, recordAnalyticsEvent name: String, properties: [AnyHashable: Any]?) {
        analyticsServicesManager.deviceManagerDidRecordEvent(name, properties: properties)
    }

    var allowDebugFeatures: Bool {
        FeatureFlags.allowDebugFeatures // NOTE: DEBUG FEATURES - DEBUG AND TEST ONLY
    }
}

// MARK: - AlertIssuer
extension DeviceDataManager: AlertIssuer {
    static let managerIdentifier = "DeviceDataManager"

    func issueAlert(_ alert: Alert) {
        alertManager?.issueAlert(alert)
    }

    func retractAlert(identifier: Alert.Identifier) {
        alertManager?.retractAlert(identifier: identifier)
    }
}

// MARK: - PersistedAlertStore
extension DeviceDataManager: PersistedAlertStore {
    func doesIssuedAlertExist(identifier: Alert.Identifier, completion: @escaping (Swift.Result<Bool, Error>) -> Void) {
        precondition(alertManager != nil)
        alertManager.doesIssuedAlertExist(identifier: identifier, completion: completion)
    }
    func lookupAllUnretracted(managerIdentifier: String, completion: @escaping (Swift.Result<[PersistedAlert], Error>) -> Void) {
        precondition(alertManager != nil)
        alertManager.lookupAllUnretracted(managerIdentifier: managerIdentifier, completion: completion)
    }
    
    func lookupAllUnacknowledgedUnretracted(managerIdentifier: String, completion: @escaping (Swift.Result<[PersistedAlert], Error>) -> Void) {
        precondition(alertManager != nil)
        alertManager.lookupAllUnacknowledgedUnretracted(managerIdentifier: managerIdentifier, completion: completion)
    }

    func recordRetractedAlert(_ alert: Alert, at date: Date) {
        precondition(alertManager != nil)
        alertManager.recordRetractedAlert(alert, at: date)
    }
}

// MARK: - CGMManagerDelegate
extension DeviceDataManager: CGMManagerDelegate {
    func cgmManagerWantsDeletion(_ manager: CGMManager) {
        dispatchPrecondition(condition: .onQueue(queue))

        log.default("CGM manager with identifier '%{public}@' wants deletion", manager.pluginIdentifier)

        DispatchQueue.main.async {
            if let cgmManagerUI = self.cgmManager as? CGMManagerUI {
                self.removeDisplayGlucoseUnitObserver(cgmManagerUI)
            }
            self.cgmManager = nil
            self.displayGlucoseUnitObservers.cleanupDeallocatedElements()
            self.settingsManager.storeSettings()
        }
    }

    func cgmManager(_ manager: CGMManager, hasNew readingResult: CGMReadingResult) {
        dispatchPrecondition(condition: .onQueue(queue))
        log.default("CGMManager:%{public}@ did update with %{public}@", String(describing: type(of: manager)), String(describing: readingResult))
        processCGMReadingResult(manager, readingResult: readingResult) {
            let now = Date()
            if case .newData = readingResult, now.timeIntervalSince(self.lastCGMLoopTrigger) > .minutes(4.2) {
                self.log.default("Triggering loop from new CGM data at %{public}@", String(describing: now))
                self.lastCGMLoopTrigger = now
                self.checkPumpDataAndLoop()
            }
        }
    }

    func cgmManager(_ manager: LoopKit.CGMManager, hasNew events: [PersistedCgmEvent]) {
        Task {
            do {
                try await cgmEventStore.add(events: events)
            } catch {
                self.log.error("Error storing cgm events: %{public}@", error.localizedDescription)
            }
        }
    }

    func startDateToFilterNewData(for manager: CGMManager) -> Date? {
        dispatchPrecondition(condition: .onQueue(queue))
        return glucoseStore.latestGlucose?.startDate
    }

    func cgmManagerDidUpdateState(_ manager: CGMManager) {
        dispatchPrecondition(condition: .onQueue(queue))
        rawCGMManager = manager.rawValue
    }

    func credentialStoragePrefix(for manager: CGMManager) -> String {
        // return string unique to this instance of the CGMManager
        return UUID().uuidString
    }
    
    func cgmManager(_ manager: CGMManager, didUpdate status: CGMManagerStatus) {
        DispatchQueue.main.async {
            if self.cgmHasValidSensorSession != status.hasValidSensorSession {
                self.cgmHasValidSensorSession = status.hasValidSensorSession
            }
            if self.cgmDeviceModel != status.device?.model {
                self.cgmDeviceModel = status.device?.model
                self.analyticsServicesManager.identifyCGMModel(self.cgmDeviceModel)
            }
        }
    }
}

// MARK: - CGMManagerOnboardingDelegate

extension DeviceDataManager: CGMManagerOnboardingDelegate {
    func cgmManagerOnboarding(didCreateCGMManager cgmManager: CGMManagerUI) {
        log.default("CGM manager with identifier '%{public}@' created", cgmManager.pluginIdentifier)
        self.cgmManager = cgmManager
    }

    func cgmManagerOnboarding(didOnboardCGMManager cgmManager: CGMManagerUI) {
        precondition(cgmManager.isOnboarded)
        log.default("CGM manager with identifier '%{public}@' onboarded", cgmManager.pluginIdentifier)

        DispatchQueue.main.async {
            self.refreshDeviceData()
            self.settingsManager.storeSettings()
        }
    }
}

// MARK: - PumpManagerDelegate
extension DeviceDataManager: PumpManagerDelegate {
    func pumpManager(_ pumpManager: PumpManager, didAdjustPumpClockBy adjustment: TimeInterval) {
        dispatchPrecondition(condition: .onQueue(queue))
        log.default("PumpManager:%{public}@ did adjust pump clock by %fs", String(describing: type(of: pumpManager)), adjustment)

        analyticsServicesManager.pumpTimeDidDrift(adjustment)
    }

    func pumpManagerDidUpdateState(_ pumpManager: PumpManager) {
        dispatchPrecondition(condition: .onQueue(queue))
        log.default("PumpManager:%{public}@ did update state", String(describing: type(of: pumpManager)))

        rawPumpManager = pumpManager.rawValue
        // An expired pod and its beeping are read from the saved state: see PodExpiry.
        let state = pumpManager.rawState
        Task { @MainActor in PodExpiryManager.shared.update(state: state) }
    }
    
    func pumpManager(_ pumpManager: PumpManager, didRequestBasalRateScheduleChange basalRateSchedule: BasalRateSchedule, completion: @escaping (Error?) -> Void) {
        saveUpdatedBasalRateSchedule(basalRateSchedule)
        completion(nil)
    }

    func pumpManagerBLEHeartbeatDidFire(_ pumpManager: PumpManager) {
        dispatchPrecondition(condition: .onQueue(queue))
        log.default("PumpManager:%{public}@ did fire heartbeat", String(describing: type(of: pumpManager)))
        refreshCGM()
    }
    
    private func refreshCGM(_ completion: (() -> Void)? = nil) {        
        guard let cgmManager = cgmManager else {
            completion?()
            return
        }

        cgmManager.fetchNewDataIfNeeded { (result) in
            self.queue.async {
                self.processCGMReadingResult(cgmManager, readingResult: result) {
                    if self.loopManager.lastLoopCompleted == nil || self.loopManager.lastLoopCompleted!.timeIntervalSinceNow < -.minutes(4.2) {
                        self.log.default("Triggering Loop from refreshCGM()")
                        self.checkPumpDataAndLoop()
                    }
                    completion?()
                }
            }
        }
    }
    
    func refreshDeviceData() {
        refreshCGM() {
            self.queue.async {
                guard let pumpManager = self.pumpManager, pumpManager.isOnboarded else {
                    return
                }
                pumpManager.ensureCurrentPumpData(completion: nil)
            }
        }
    }

    func pumpManagerMustProvideBLEHeartbeat(_ pumpManager: PumpManager) -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        return pumpManagerMustProvideBLEHeartbeat
    }

    private var pumpManagerMustProvideBLEHeartbeat: Bool {
        /// Controls the management of the RileyLink timer tick, which is a reliably-changing BLE
        /// characteristic which can cause the app to wake. For most users, the G5 Transmitter and
        /// G4 Receiver are reliable as hearbeats, but users who find their resources extremely constrained
        /// due to greedy apps or older devices may choose to always enable the timer by always setting `true`
        return !(cgmManager?.providesBLEHeartbeat == true)
    }

    func pumpManager(_ pumpManager: PumpManager, didUpdate status: PumpManagerStatus, oldStatus: PumpManagerStatus) {
        dispatchPrecondition(condition: .onQueue(queue))
        log.default("PumpManager:%{public}@ did update status: %{public}@", String(describing: type(of: pumpManager)), String(describing: status))

        doseStore.device = status.device

        if status.device.model != oldStatus.device.model {
            analyticsServicesManager.identifyPumpModel(status.device.model)
        }
        
        if let newBatteryValue = status.pumpBatteryChargeRemaining,
           let oldBatteryValue = oldStatus.pumpBatteryChargeRemaining,
           newBatteryValue - oldBatteryValue >= LoopConstants.batteryReplacementDetectionThreshold {
            analyticsServicesManager.pumpBatteryWasReplaced()
        }

        if status.basalDeliveryState != oldStatus.basalDeliveryState {
            loopManager.basalDeliveryState = status.basalDeliveryState
        }

        updatePumpIsAllowingAutomation(status: status)

        // Update the pump-schedule based settings
        loopManager.setScheduleTimeZone(status.timeZone)
        
        if status.insulinType != oldStatus.insulinType {
            loopManager.pumpInsulinType = status.insulinType
            DispatchQueue.main.async {
                self.settingsManager.pumpInsulinTypeDidChange()
            }
        }
        
        if status.deliveryIsUncertain != oldStatus.deliveryIsUncertain {
            DispatchQueue.main.async {
                if status.deliveryIsUncertain {
                    self.deliveryUncertaintyAlertManager?.showAlert()
                } else {
                    self.deliveryUncertaintyAlertManager?.clearAlert()
                }
            }
        }
    }

    func updatePumpIsAllowingAutomation(status: PumpManagerStatus) {
        if case .tempBasal(let dose) = status.basalDeliveryState, !(dose.automatic ?? true), dose.endDate > Date() {
            pumpIsAllowingAutomation = false
        } else {
            pumpIsAllowingAutomation = true
        }
    }

    func pumpManagerPumpWasReplaced(_ pumpManager: PumpManager) {
    }
    
    func pumpManagerWillDeactivate(_ pumpManager: PumpManager) {
        dispatchPrecondition(condition: .onQueue(queue))

        log.default("Pump manager with identifier '%{public}@' will deactivate", pumpManager.pluginIdentifier)

        DispatchQueue.main.async {
            self.pumpManager = nil
            self.deliveryUncertaintyAlertManager = nil
            self.settingsManager.storeSettings()
        }
    }

    func pumpManager(_ pumpManager: PumpManager, didUpdatePumpRecordsBasalProfileStartEvents pumpRecordsBasalProfileStartEvents: Bool) {
        dispatchPrecondition(condition: .onQueue(queue))
        log.default("PumpManager:%{public}@ did update pumpRecordsBasalProfileStartEvents to %{public}@", String(describing: type(of: pumpManager)), String(describing: pumpRecordsBasalProfileStartEvents))

        doseStore.pumpRecordsBasalProfileStartEvents = pumpRecordsBasalProfileStartEvents
    }

    func pumpManager(_ pumpManager: PumpManager, didError error: PumpManagerError) {
        dispatchPrecondition(condition: .onQueue(queue))
        log.error("PumpManager:%{public}@ did error: %{public}@", String(describing: type(of: pumpManager)), String(describing: error))

        setLastError(error: error)
    }

    func pumpManager(
        _ pumpManager: PumpManager,
        hasNewPumpEvents events: [NewPumpEvent],
        lastReconciliation: Date?,
        replacePendingEvents: Bool,
        completion: @escaping (_ error: Error?) -> Void)
    {
        dispatchPrecondition(condition: .onQueue(queue))
        log.default("PumpManager:%{public}@ hasNewPumpEvents (lastReconciliation = %{public}@)", String(describing: type(of: pumpManager)), String(describing: lastReconciliation))

        doseStore.addPumpEvents(events, lastReconciliation: lastReconciliation, replacePendingEvents: replacePendingEvents) { (error) in
            if let error = error {
                self.log.error("Failed to addPumpEvents to DoseStore: %{public}@", String(describing: error))
            }

            completion(error)

            if error == nil {
                NotificationCenter.default.post(name: .PumpEventsAdded, object: self, userInfo: nil)
            }
        }
    }

    func pumpManager(_ pumpManager: PumpManager, didReadReservoirValue units: Double, at date: Date, completion: @escaping (_ result: Swift.Result<(newValue: ReservoirValue, lastValue: ReservoirValue?, areStoredValuesContinuous: Bool), Error>) -> Void) {
        dispatchPrecondition(condition: .onQueue(queue))
        log.default("PumpManager:%{public}@ did read reservoir value", String(describing: type(of: pumpManager)))

        loopManager.addReservoirValue(units, at: date) { (result) in
            switch result {
            case .failure(let error):
                self.log.error("Failed to addReservoirValue: %{public}@", String(describing: error))
                completion(.failure(error))
            case .success(let (newValue, lastValue, areStoredValuesContinuous)):
                completion(.success((newValue: newValue, lastValue: lastValue, areStoredValuesContinuous: areStoredValuesContinuous)))
            }
        }
    }

    func startDateToFilterNewPumpEvents(for manager: PumpManager) -> Date {
        dispatchPrecondition(condition: .onQueue(queue))
        return doseStore.pumpEventQueryAfterDate
    }

    var automaticDosingEnabled: Bool {
        automaticDosingStatus.automaticDosingEnabled
    }
}

// MARK: - PumpManagerOnboardingDelegate

extension DeviceDataManager: PumpManagerOnboardingDelegate {
    func pumpManagerOnboarding(didCreatePumpManager pumpManager: PumpManagerUI) {
        log.default("Pump manager with identifier '%{public}@' created", pumpManager.pluginIdentifier)
        self.pumpManager = pumpManager
    }

    func pumpManagerOnboarding(didOnboardPumpManager pumpManager: PumpManagerUI) {
        precondition(pumpManager.isOnboarded)
        log.default("Pump manager with identifier '%{public}@' onboarded", pumpManager.pluginIdentifier)

        DispatchQueue.main.async {
            self.refreshDeviceData()
            self.settingsManager.storeSettings()
        }
    }

    func pumpManagerOnboarding(didPauseOnboarding pumpManager: PumpManagerUI) {
        
    }
}

// MARK: - AlertStoreDelegate
extension DeviceDataManager: AlertStoreDelegate {
    func alertStoreHasUpdatedAlertData(_ alertStore: AlertStore) {
        remoteDataServicesManager.triggerUpload(for: .alert)
    }
}

// MARK: - CarbStoreDelegate
extension DeviceDataManager: CarbStoreDelegate {
    func carbStoreHasUpdatedCarbData(_ carbStore: CarbStore) {
        remoteDataServicesManager.triggerUpload(for: .carb)
    }

    func carbStore(_ carbStore: CarbStore, didError error: CarbStore.CarbStoreError) {}
}

// MARK: - DoseStoreDelegate
extension DeviceDataManager: DoseStoreDelegate {
    func doseStoreHasUpdatedPumpEventData(_ doseStore: DoseStore) {
        remoteDataServicesManager.triggerUpload(for: .pumpEvent)
    }
}

// MARK: - DosingDecisionStoreDelegate
extension DeviceDataManager: DosingDecisionStoreDelegate {
    func dosingDecisionStoreHasUpdatedDosingDecisionData(_ dosingDecisionStore: DosingDecisionStore) {
        remoteDataServicesManager.triggerUpload(for: .dosingDecision)
    }
}

// MARK: - GlucoseStoreDelegate
extension DeviceDataManager: GlucoseStoreDelegate {
    func glucoseStoreHasUpdatedGlucoseData(_ glucoseStore: GlucoseStore) {
        remoteDataServicesManager.triggerUpload(for: .glucose)
    }
}

// MARK: - InsulinDeliveryStoreDelegate
extension DeviceDataManager: InsulinDeliveryStoreDelegate {
    func insulinDeliveryStoreHasUpdatedDoseData(_ insulinDeliveryStore: InsulinDeliveryStore) {
        remoteDataServicesManager.triggerUpload(for: .dose)
    }
}

// MARK: - CgmEventStoreDelegate
extension DeviceDataManager: CgmEventStoreDelegate {
    func cgmEventStoreHasUpdatedData(_ cgmEventStore: LoopKit.CgmEventStore) {
        remoteDataServicesManager.triggerUpload(for: .cgmEvent)
    }
}


// MARK: - TestingPumpManager
extension DeviceDataManager {
    func deleteTestingPumpData(completion: ((Error?) -> Void)? = nil) {
        guard let testingPumpManager = pumpManager as? TestingPumpManager else {
            completion?(nil)
            return
        }

        let devicePredicate = HKQuery.predicateForObjects(from: [testingPumpManager.testingDevice])
        let insulinDeliveryStore = doseStore.insulinDeliveryStore
        
        doseStore.resetPumpData { doseStoreError in
            guard doseStoreError == nil else {
                completion?(doseStoreError!)
                return
            }

            let insulinSharingDenied = self.healthStore.authorizationStatus(for: HealthKitSampleStore.insulinQuantityType) == .sharingDenied
            guard !insulinSharingDenied else {
                // only clear cache since access to health kit is denied
                insulinDeliveryStore.purgeCachedInsulinDeliveryObjects() { error in
                    completion?(error)
                }
                return
            }
            
            insulinDeliveryStore.purgeAllDoseEntries(healthKitPredicate: devicePredicate) { error in
                completion?(error)
            }
        }
    }

    func deleteTestingCGMData(completion: ((Error?) -> Void)? = nil) {
        guard let testingCGMManager = cgmManager as? TestingCGMManager else {
            completion?(nil)
            return
        }
        
        let glucoseSharingDenied = self.healthStore.authorizationStatus(for: HealthKitSampleStore.glucoseType) == .sharingDenied
        guard !glucoseSharingDenied else {
            // only clear cache since access to health kit is denied
            glucoseStore.purgeCachedGlucoseObjects() { error in
                completion?(error)
            }
            return
        }

        let predicate = HKQuery.predicateForObjects(from: [testingCGMManager.testingDevice])
        glucoseStore.purgeAllGlucoseSamples(healthKitPredicate: predicate) { error in
            completion?(error)
        }
    }
}

// MARK: - LoopDataManagerDelegate
extension DeviceDataManager: LoopDataManagerDelegate {
    func roundBasalRate(unitsPerHour: Double) -> Double {
        guard let pumpManager = pumpManager else {
            return unitsPerHour
        }

        return pumpManager.roundToSupportedBasalRate(unitsPerHour: unitsPerHour)
    }

    func roundBolusVolume(units: Double) -> Double {
        guard let pumpManager = pumpManager else {
            return units
        }

        let rounded = pumpManager.roundToSupportedBolusVolume(units: units)
        self.log.default("Rounded %{public}@ to %{public}@", String(describing: units), String(describing: rounded))

        return rounded
    }
    
    func loopDataManager(_ manager: LoopDataManager, estimateBolusDuration units: Double) -> TimeInterval? {
        pumpManager?.estimatedDuration(toBolus: units)
    }

    func loopDataManager(
        _ manager: LoopDataManager,
        didRecommend automaticDose: (recommendation: AutomaticDoseRecommendation, date: Date),
        completion: @escaping (LoopError?) -> Void
    ) {
        guard let pumpManager = pumpManager else {
            completion(LoopError.configurationError(.pumpManager))
            return
        }
        
        guard !pumpManager.status.deliveryIsUncertain else {
            completion(LoopError.connectionError)
            return
        }

        log.default("LoopManager did recommend dose: %{public}@", String(describing: automaticDose.recommendation))

        crashRecoveryManager.dosingStarted(dose: automaticDose.recommendation)
        doseEnactor.enact(recommendation: automaticDose.recommendation, with: pumpManager) { pumpManagerError in
            completion(pumpManagerError.map { .pumpManagerError($0) })
            self.crashRecoveryManager.dosingFinished()
        }
    }

}

extension Notification.Name {
    static let PumpManagerChanged = Notification.Name(rawValue:  "com.loopKit.notification.PumpManagerChanged")
    static let CGMManagerChanged = Notification.Name(rawValue:  "com.loopKit.notification.CGMManagerChanged")
    static let PumpEventsAdded = Notification.Name(rawValue:  "com.loopKit.notification.PumpEventsAdded")
}

// MARK: - ServicesManagerDosingDelegate

extension DeviceDataManager: ServicesManagerDosingDelegate {
    
    func deliverBolus(amountInUnits: Double, knownDosesUntil: Date?) async throws {
        // A remote command is fetched right after a Loop run, which is when Loop's own automatic
        // bolus is being delivered. The pump refuses a second bolus meanwhile, so wait for Loop's
        // own dose to finish instead of rejecting the remote one.
        //
        // On 24 November 2026 a remote bolus was refused with «Bolus pågår» less than a second after
        // Loop's own 0.05 U: the pod was still delivering it, and Omnipod reports that as a
        // communication error, not a device state. So wait for the time the pump said the automatic
        // bolus takes too, and when the pump refuses for certain (nothing given) while it may still
        // be busy with Loop's own bolus, wait and try again.
        await waitForAutomaticBolusToFinish()
        var attempt = 1
        while true {
            do {
                // Checked against the log of doses given by hand at the moment it is sent to the pump,
                // so a dose given on the phone during the wait stops it too.
                try await enactBolus(units: amountInUnits, activationType: .manualNoRecommendation, source: .remote, knownDosesUntil: knownDosesUntil)
                return
            } catch let error as PumpManagerError {
                let running = await automaticBolusIsRunning()
                let busy = running || automaticBolusMayStillRun(margin: Self.remoteBolusRetryAfterAutomatic)
                guard Self.mayRetryRemoteBolus(after: error, attempt: attempt, pumpMayBeBusy: busy) else {
                    throw error
                }
                log.default("Remote bolus refused while Loop's own bolus may still run (%{public}@); trying again", String(describing: error))
                attempt += 1
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                await waitForAutomaticBolusToFinish()
            }
        }
    }

    /// A remote bolus refused this long after Loop's own automatic one should have ended may have
    /// been refused because of it: Omnipod's estimate and the pod's own clock differ a little.
    static let remoteBolusRetryAfterAutomatic: TimeInterval = 30
    static let remoteBolusAttempts = 3

    /// Only a refusal that gave nothing for certain, and only while Loop's own bolus may have been
    /// the reason. An uncertain delivery is never tried again: the first may have been given.
    static func mayRetryRemoteBolus(after error: PumpManagerError, attempt: Int, pumpMayBeBusy: Bool) -> Bool {
        guard attempt < remoteBolusAttempts, pumpMayBeBusy else { return false }
        switch error {
        case .communication, .deviceState:
            return true
        case .configuration, .connection, .uncertainDelivery:
            return false
        }
    }

    /// Loop's own last automatic bolus may still be running `margin` after the pump said it ends.
    private func automaticBolusMayStillRun(margin: TimeInterval, now: Date = Date()) -> Bool {
        guard let last = lastAutomaticBolus.value else { return false }
        return now < last.start.addingTimeInterval(last.duration + margin)
    }

    func waitForAutomaticBolusToFinish() async {
        await waitForAutomaticBolusToFinish(timeout: 60)
    }

    func manualBolusRecommendation(consideringPotentialCarbEntry carbEntry: NewCarbEntry) async -> Double? {
        // The same calculation as the bolus screen (`BolusEntryViewModel.computeBolusRecommendation`).
        await withCheckedContinuation { continuation in
            loopManager.getLoopState { _, state in
                do {
                    let recommendation = try state.recommendBolus(
                        consideringPotentialCarbEntry: carbEntry,
                        replacingCarbEntry: nil,
                        considerPositiveVelocityAndRC: FeatureFlags.usePositiveMomentumAndRCForManualBoluses
                    )
                    continuation.resume(returning: recommendation.map { max(0, $0.amount) })
                } catch {
                    self.log.default("No bolus recommendation for a remote meal: %{public}@", String(describing: error))
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    func roundDownToSupportedBolusVolume(units: Double) -> Double? {
        guard let pumpManager else { return nil }
        return RemoteMealBolusRunner.roundDown(units, supportedVolumes: pumpManager.supportedBolusVolumes) {
            pumpManager.roundToSupportedBolusVolume(units: $0)
        }
    }

    /// Waits up to a minute while the pump is busy with a bolus Loop gave itself. A bolus someone
    /// gave by hand is not waited for: the remote one then fails, as it would have.
    @MainActor
    private func waitForAutomaticBolusToFinish(timeout: TimeInterval) async {
        let deadline = Date().addingTimeInterval(timeout)
        // The pump manager can stop reporting the bolus before the pump is done with it.
        while Date() < deadline, automaticBolusIsRunning() || automaticBolusMayStillRun(margin: 2) {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }

    @MainActor
    private func automaticBolusIsRunning() -> Bool {
        guard let bolusState = pumpManager?.status.bolusState else { return false }
        switch bolusState {
        case .noBolus:
            return false
        case .initiating, .canceling:
            // Short-lived; it is Loop's own unless someone is at the phone, and then waiting is harmless.
            return true
        case .inProgress(let dose):
            return dose.automatic == true
        }
    }

    func logPenDose(amountInUnits: Double, givenAt: Date) {
        loopManager.addManuallyEnteredDose(startDate: givenAt, units: amountInUnits, insulinType: pumpInsulinType)
        ManualDoseLog.shared.logged(units: amountInUnits, source: .pen, givenAt: givenAt)
    }

    func remoteTherapySettingsPumpIncrements() -> RemoteTherapySettingsPumpIncrements? {
        return pumpManager.map {
            RemoteTherapySettingsPumpIncrements(basalRates: $0.supportedBasalRates,
                                                maximumBolusVolumes: $0.supportedMaximumBolusVolumes,
                                                maximumBasalScheduleEntryCount: $0.maximumBasalScheduleEntryCount)
        }
    }

    func syncRemoteDeliveryLimits(_ deliveryLimits: DeliveryLimits) async throws -> DeliveryLimits {
        return try await withCheckedThrowingContinuation { continuation in
            syncDeliveryLimits(deliveryLimits: deliveryLimits) { result in
                continuation.resume(with: result)
            }
        }
    }

    func syncRemoteBasalRateSchedule(items: [RepeatingScheduleValue<Double>]) async throws -> BasalRateSchedule {
        // `syncBasalRateSchedule(items:completion:)` never completes without a pump.
        guard let pumpManager else {
            throw ServicesManager.TherapySettingsActionError.noPump
        }
        return try await withCheckedThrowingContinuation { continuation in
            pumpManager.syncBasalRateSchedule(items: items) { result in
                continuation.resume(with: result)
            }
        }
    }
}

// MARK: - Critical Event Log Export

extension DeviceDataManager {
    private static var criticalEventLogHistoricalExportBackgroundTaskIdentifier: String { "com.loopkit.background-task.critical-event-log.historical-export" }

    public static func registerCriticalEventLogHistoricalExportBackgroundTask(_ handler: @escaping (BGProcessingTask) -> Void) -> Bool {
        return BGTaskScheduler.shared.register(forTaskWithIdentifier: criticalEventLogHistoricalExportBackgroundTaskIdentifier, using: nil) { handler($0 as! BGProcessingTask) }
    }

    public func handleCriticalEventLogHistoricalExportBackgroundTask(_ task: BGProcessingTask) {
        dispatchPrecondition(condition: .notOnQueue(.main))

        scheduleCriticalEventLogHistoricalExportBackgroundTask(isRetry: true)

        let exporter = criticalEventLogExportManager.createHistoricalExporter()

        task.expirationHandler = {
            self.log.default("Invoked critical event log historical export background task expiration handler - cancelling exporter")
            exporter.cancel()
        }

        DispatchQueue.global(qos: .background).async {
            exporter.export() { error in
                if let error = error {
                    self.log.error("Critical event log historical export errored: %{public}@", String(describing: error))
                }

                self.scheduleCriticalEventLogHistoricalExportBackgroundTask(isRetry: error != nil && !exporter.isCancelled)
                task.setTaskCompleted(success: error == nil)

                self.log.default("Completed critical event log historical export background task")
            }
        }
    }

    public func scheduleCriticalEventLogHistoricalExportBackgroundTask(isRetry: Bool = false) {
        do {
            let earliestBeginDate = isRetry ? criticalEventLogExportManager.retryExportHistoricalDate() : criticalEventLogExportManager.nextExportHistoricalDate()
            let request = BGProcessingTaskRequest(identifier: Self.criticalEventLogHistoricalExportBackgroundTaskIdentifier)
            request.earliestBeginDate = earliestBeginDate
            request.requiresExternalPower = true

            try BGTaskScheduler.shared.submit(request)

            log.default("Scheduled critical event log historical export background task: %{public}@", ISO8601DateFormatter().string(from: earliestBeginDate))
        } catch let error {
            #if IOS_SIMULATOR
            log.debug("Failed to schedule critical event log export background task due to running on simulator")
            #else
            log.error("Failed to schedule critical event log export background task: %{public}@", String(describing: error))
            #endif
        }
    }

    public func removeExportsDirectory() -> Error? {
        let fileManager = FileManager.default
        let exportsDirectoryURL = fileManager.exportsDirectoryURL

        guard fileManager.fileExists(atPath: exportsDirectoryURL.path) else {
            return nil
        }

        do {
            try fileManager.removeItem(at: exportsDirectoryURL)
        } catch let error {
            return error
        }

        return nil
    }
}

// MARK: - Simulated Core Data

extension DeviceDataManager {
    func generateSimulatedHistoricalCoreData(completion: @escaping (Error?) -> Void) {
        guard FeatureFlags.simulatedCoreDataEnabled else {
            fatalError("\(#function) should be invoked only when simulated core data is enabled")
        }

        settingsManager.settingsStore.generateSimulatedHistoricalSettingsObjects() { error in
            guard error == nil else {
                completion(error)
                return
            }
            self.loopManager.generateSimulatedHistoricalCoreData() { error in
                guard error == nil else {
                    completion(error)
                    return
                }
                self.deviceLog.generateSimulatedHistoricalDeviceLogEntries() { error in
                    guard error == nil else {
                        completion(error)
                        return
                    }
                    self.alertManager.alertStore.generateSimulatedHistoricalStoredAlerts(completion: completion)
                }
            }
        }
    }

    func purgeHistoricalCoreData(completion: @escaping (Error?) -> Void) {
        guard FeatureFlags.simulatedCoreDataEnabled else {
            fatalError("\(#function) should be invoked only when simulated core data is enabled")
        }

        alertManager.alertStore.purgeHistoricalStoredAlerts() { error in
            guard error == nil else {
                completion(error)
                return
            }
            self.deviceLog.purgeHistoricalDeviceLogEntries() { error in
                guard error == nil else {
                    completion(error)
                    return
                }
                self.loopManager.purgeHistoricalCoreData { error in
                    guard error == nil else {
                        completion(error)
                        return
                    }
                    self.settingsManager.purgeHistoricalSettingsObjects(completion: completion)
                }
            }
        }
    }
}

fileprivate extension FileManager {
    var exportsDirectoryURL: URL {
        let applicationSupportDirectory = try! url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return applicationSupportDirectory.appendingPathComponent(Bundle.main.bundleIdentifier!).appendingPathComponent("Exports")
    }
}

//MARK: - CGMStalenessMonitorDelegate protocol conformance

extension GlucoseStore : CGMStalenessMonitorDelegate { }


//MARK: TherapySettingsViewModelDelegate
struct CancelTempBasalFailedError: LocalizedError {
    let reason: Error?
    
    var errorDescription: String? {
        return String(format: NSLocalizedString("%@%@ was unable to cancel your current temporary basal rate, which is higher than the new Max Basal limit you have set. This may result in higher insulin delivery than desired.\n\nConsider suspending insulin delivery manually and then immediately resuming to enact basal delivery with the new limit in place.",
                                                comment: "Alert text for failing to cancel temp basal (1: reason description, 2: app name)"),
                      reasonString, Bundle.main.bundleDisplayName)
    }
    
    private var reasonString: String {
        let paragraphEnd = ".\n\n"
        if let localizedError = reason as? LocalizedError {
            let errors = [localizedError.errorDescription, localizedError.failureReason, localizedError.recoverySuggestion].compactMap { $0 }
            if !errors.isEmpty {
                return errors.joined(separator: ". ") + paragraphEnd
            }
        }
        return reason.map { $0.localizedDescription + paragraphEnd } ?? ""
    }
}

//MARK: - RemoteDataServicesManagerDelegate protocol conformance

extension DeviceDataManager : RemoteDataServicesManagerDelegate {
    var shouldSyncToRemoteService: Bool {
        guard let cgmManager = cgmManager else {
            return true
        }
        return cgmManager.shouldSyncToRemoteService
    }
}

extension DeviceDataManager: TherapySettingsViewModelDelegate {
    
    func syncBasalRateSchedule(items: [RepeatingScheduleValue<Double>], completion: @escaping (Swift.Result<BasalRateSchedule, Error>) -> Void) {
        pumpManager?.syncBasalRateSchedule(items: items, completion: completion)
    }
    
    func syncDeliveryLimits(deliveryLimits: DeliveryLimits, completion: @escaping (Swift.Result<DeliveryLimits, Error>) -> Void) {
        // FIRST we need to check to make sure if we have to cancel temp basal first
        loopManager.maxTempBasalSavePreflight(unitsPerHour: deliveryLimits.maximumBasalRate?.doubleValue(for: .internationalUnitsPerHour)) { [weak self] error in
            if let error = error {
                completion(.failure(CancelTempBasalFailedError(reason: error)))
            } else if let pumpManager = self?.pumpManager {
                pumpManager.syncDeliveryLimits(limits: deliveryLimits, completion: completion)
            } else {
                completion(.success(deliveryLimits))
            }
        }
    }
    
    func saveCompletion(therapySettings: TherapySettings) {

        loopManager.mutateSettings { settings in
            settings.glucoseTargetRangeSchedule = therapySettings.glucoseTargetRangeSchedule
            settings.preMealTargetRange = therapySettings.correctionRangeOverrides?.preMeal
            settings.legacyWorkoutTargetRange = therapySettings.correctionRangeOverrides?.workout
            settings.suspendThreshold = therapySettings.suspendThreshold
            settings.basalRateSchedule = therapySettings.basalRateSchedule
            settings.maximumBasalRatePerHour = therapySettings.maximumBasalRatePerHour
            settings.maximumBolus = therapySettings.maximumBolus
            settings.defaultRapidActingModel = therapySettings.defaultRapidActingModel
            settings.carbRatioSchedule = therapySettings.carbRatioSchedule
            settings.insulinSensitivitySchedule = therapySettings.insulinSensitivitySchedule
        }
    }
    
    func pumpSupportedIncrements() -> PumpSupportedIncrements? {
        return pumpManager.map {
            PumpSupportedIncrements(basalRates: $0.supportedBasalRates,
                                    bolusVolumes: $0.supportedBolusVolumes,
                                    maximumBolusVolumes: $0.supportedMaximumBolusVolumes,
                                    maximumBasalScheduleEntryCount: $0.maximumBasalScheduleEntryCount)
        }
    }
}

extension DeviceDataManager {
    func addDisplayGlucoseUnitObserver(_ observer: DisplayGlucoseUnitObserver) {
        let queue = DispatchQueue.main
        displayGlucoseUnitObservers.insert(observer, queue: queue)
        queue.async {
            observer.unitDidChange(to: self.displayGlucosePreference.unit)
        }
    }

    func removeDisplayGlucoseUnitObserver(_ observer: DisplayGlucoseUnitObserver) {
        displayGlucoseUnitObservers.removeElement(observer)
    }

    func notifyObserversOfDisplayGlucoseUnitChange(to displayGlucoseUnit: HKUnit) {
        self.displayGlucoseUnitObservers.forEach {
            $0.unitDidChange(to: displayGlucoseUnit)
        }
    }
}

extension DeviceDataManager: DeviceSupportDelegate {
    var availableSupports: [SupportUI] { [cgmManager, pumpManager].compactMap { $0 as? SupportUI } }

    func generateDiagnosticReport(_ completion: @escaping (_ report: String) -> Void) {
        self.loopManager.generateDiagnosticReport { (loopReport) in

            let logDurationHours = 84.0

            self.alertManager.getStoredEntries(startDate: Date() - .hours(logDurationHours)) { (alertReport) in
                self.deviceLog.getLogEntries(startDate: Date() - .hours(logDurationHours)) { (result) in
                    let deviceLogReport: String
                    switch result {
                    case .failure(let error):
                        deviceLogReport = "Error fetching entries: \(error)"
                    case .success(let entries):
                        deviceLogReport = entries.map { "* \($0.timestamp) \($0.managerIdentifier) \($0.deviceIdentifier ?? "") \($0.type) \($0.message)" }.joined(separator: "\n")
                    }

                    let submodulesInfo = BuildDetails.default.submodules
                        .sorted(by: { $0.key < $1.key })
                        .map { key, value in
                            "*   \(key): \(value.branch), \(value.commitSHA)"
                        }
                        .joined(separator: "\n")

                    let report = [
                        "## Build Details",
                        "* appNameAndVersion: \(Bundle.main.localizedNameAndVersion)",
                        "* profileExpiration: \(BuildDetails.default.profileExpirationString)",
                        "* sourceRoot: \(BuildDetails.default.sourceRoot ?? "N/A")",
                        "* buildDateString: \(BuildDetails.default.buildDateString ?? "N/A")",
                        "* xcodeVersion: \(BuildDetails.default.xcodeVersion ?? "N/A")",
                        "* Workspace branch: \(BuildDetails.default.workspaceGitBranch ?? "N/A")",
                        "* Workspace SHA: \(BuildDetails.default.workspaceGitRevision ?? "N/A")",
                        "* Customizations: \(BuildDetails.default.customizations.isEmpty ? "None" : BuildDetails.default.customizations.joined(separator: ", "))",
                        "* Submodule name: branch, SHA",
                        "\(submodulesInfo)",
                        "",
                        "## FeatureFlags",
                        "\(FeatureFlags)",
                        "",
                        alertReport,
                        "",
                        "## DeviceDataManager",
                        "* launchDate: \(self.launchDate)",
                        "* lastError: \(String(describing: self.lastError))",
                        "",
                        "cacheStore: \(String(reflecting: self.cacheStore))",
                        "",
                        self.cgmManager != nil ? String(reflecting: self.cgmManager!) : "cgmManager: nil",
                        "",
                        self.pumpManager != nil ? String(reflecting: self.pumpManager!) : "pumpManager: nil",
                        "",
                        "## Device Communication Log",
                        deviceLogReport,
                        "",
                        String(reflecting: self.watchManager!),
                        "",
                        String(reflecting: self.statusExtensionManager!),
                        "",
                        loopReport,
                        ].joined(separator: "\n")

                    completion(report)
                }
            }
        }
    }
}

extension DeviceDataManager: DeviceStatusProvider {}

extension DeviceDataManager {
    var detectedSystemTimeOffset: TimeInterval { trustedTimeChecker.detectedSystemTimeOffset }
}
