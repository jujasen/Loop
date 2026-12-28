//
//  StatusTableViewController.swift
//  Naterade
//
//  Created by Nathan Racklyeft on 9/6/15.
//  Copyright © 2015 Nathan Racklyeft. All rights reserved.
//

import UIKit
import HealthKit
import SwiftUI
import Intents
import LoopCore
import LoopKit
import LoopKitUI
import LoopTestingKit
import LoopUI
import SwiftCharts
import os.log
import Combine
import WidgetKit


private extension RefreshContext {
    static let all: Set<RefreshContext> = [.status, .glucose, .insulin, .carbs, .targets]
}

final class StatusTableViewController: LoopChartsTableViewController {

    private let log = OSLog(category: "StatusTableViewController")

    lazy var carbFormatter: QuantityFormatter = QuantityFormatter(for: .gram())

    var onboardingManager: OnboardingManager!

    var testingScenariosManager: TestingScenariosManager!

    var automaticDosingStatus: AutomaticDosingStatus!
    
    var alertPermissionsChecker: AlertPermissionsChecker!

    var alertMuter: AlertMuter!

    var supportManager: SupportManager!

    lazy private var cancellables = Set<AnyCancellable>()

    override func viewDidLoad() {

        super.viewDidLoad()
        
        setupToolbarItems()
        
        tableView.register(BolusProgressTableViewCell.nib(), forCellReuseIdentifier: BolusProgressTableViewCell.className)
        tableView.register(AlertPermissionsDisabledWarningCell.self, forCellReuseIdentifier: AlertPermissionsDisabledWarningCell.className)
        tableView.register(MuteAlertsWarningCell.self, forCellReuseIdentifier: MuteAlertsWarningCell.className)
        tableView.register(BolusRecoveryBannerCell.self, forCellReuseIdentifier: BolusRecoveryBannerCell.className)
        tableView.register(LowWatchCell.self, forCellReuseIdentifier: LowWatchCell.className)
        tableView.register(HighWatchCell.self, forCellReuseIdentifier: HighWatchCell.className)
        tableView.register(PodExpiryCell.self, forCellReuseIdentifier: PodExpiryCell.className)
        tableView.register(ChartDetailsHeaderCell.self, forCellReuseIdentifier: ChartDetailsHeaderCell.className)
        tableView.register(ChartDetailsNavigationCell.self, forCellReuseIdentifier: ChartDetailsNavigationCell.className)
        tableView.register(HomeHeaderTableViewCell.self, forCellReuseIdentifier: HomeHeaderTableViewCell.className)
        tableView.register(HomeStatsTableViewCell.self, forCellReuseIdentifier: HomeStatsTableViewCell.className)

        if #available(iOS 17.0, *) {
            tableView.register(BGChartTableViewCell.self, forCellReuseIdentifier: Self.bgChartCellIdentifier)
            tableView.register(GlucoseStatsTableViewCell.self, forCellReuseIdentifier: Self.glucoseStatsCellIdentifier)
            tableView.register(HomeChartCardTableViewCell.self, forCellReuseIdentifier: HomeChartCardTableViewCell.className)
            // The chart latches a press into inspect mode after 0.2 s; the
            // table's default touch delay would swallow that.
            tableView.delaysContentTouches = false
        }
        updateChartGlucoseUnit()

        if FeatureFlags.predictedGlucoseChartClampEnabled {
            statusCharts.glucose.glucoseDisplayRange = LoopConstants.glucoseChartDefaultDisplayBoundClamped
        } else {
            statusCharts.glucose.glucoseDisplayRange = LoopConstants.glucoseChartDefaultDisplayBound
        }

        registerPumpManager()
        registerCGMManager()

        let notificationCenter = NotificationCenter.default

        notificationObservers += [
            notificationCenter.addObserver(forName: .LoopDataUpdated, object: deviceManager.loopManager, queue: nil) { [weak self] note in
                let rawContext = note.userInfo?[LoopDataManager.LoopUpdateContextKey] as! LoopDataManager.LoopUpdateContext.RawValue
                let context = LoopDataManager.LoopUpdateContext(rawValue: rawContext)
                DispatchQueue.main.async {
                    switch context {
                    case .none, .insulin?:
                        self?.refreshContext.formUnion([.status, .insulin])
                    case .preferences?:
                        self?.refreshContext.formUnion([.status, .targets])
                    case .carbs?:
                        self?.refreshContext.update(with: .carbs)
                    case .glucose?:
                        self?.refreshContext.formUnion([.glucose, .carbs])
                    case .loopFinished?:
                        self?.refreshContext.update(with: .insulin)
                    }

                    self?.hudView?.loopCompletionHUD.loopInProgress = false
                    self?.homeStatusModel.loopInProgress = false
                    self?.log.debug("[reloadData] from notification with context %{public}@", String(describing: context))
                    self?.reloadData(animated: true)
                }
                
                WidgetCenter.shared.reloadAllTimelines()
            },
            notificationCenter.addObserver(forName: .LoopRunning, object: deviceManager.loopManager, queue: nil) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.hudView?.loopCompletionHUD.loopInProgress = true
                    self?.homeStatusModel.loopInProgress = true
                }
            },
            notificationCenter.addObserver(forName: .PumpManagerChanged, object: deviceManager, queue: nil) { [weak self] (notification: Notification) in
                DispatchQueue.main.async {
                    self?.registerPumpManager()
                    self?.configurePumpManagerHUDViews()
                    self?.updateToolbarItems()
                }
            },
            notificationCenter.addObserver(forName: .CGMManagerChanged, object: deviceManager, queue: nil) { [weak self] (notification: Notification) in
                DispatchQueue.main.async {
                    self?.registerCGMManager()
                    self?.configureCGMManagerHUDViews()
                    self?.updateToolbarItems()
                }
            },
            notificationCenter.addObserver(forName: .PumpEventsAdded, object: deviceManager, queue: nil) { [weak self] (notification: Notification) in
                DispatchQueue.main.async {
                    self?.refreshContext.update(with: .insulin)
                    self?.reloadData(animated: true)
                }
            },
            // A new time-in-range range: the green band and the statistics count again.
            notificationCenter.addObserver(forName: .timeInRangeChanged, object: nil, queue: nil) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.refreshContext.update(with: .glucose)
                    self?.reloadData(animated: false)
                }
            },
            // The chart and statistics rows are sized from the text they hold, so a change
            // to the text size in iOS Settings has to re-measure them.
            notificationCenter.addObserver(forName: UIContentSizeCategory.didChangeNotification, object: nil, queue: nil) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self, self.isViewLoaded else { return }
                    self.tableView.reloadSections(IndexSet(integer: Section.charts.rawValue), with: .none)
                    self.updateScrollEnabled()
                }
            },
        ]

        automaticDosingStatus.$automaticDosingEnabled
            .receive(on: DispatchQueue.main)
            .sink { self.automaticDosingStatusChanged($0) }
            .store(in: &cancellables)

        deviceManager.manualBolusRecovery.$attempt
            .receive(on: DispatchQueue.main)
            .sink { [weak self] attempt in
                guard let self else { return }
                // Take the snapshot and tell the table in the same turn — see
                // `bolusRecoveryAttempt`.
                self.bolusRecoveryAttempt = attempt
                guard self.isViewLoaded else { return }
                self.tableView.reloadSections(IndexSet(integer: Section.bolusRecovery.rawValue), with: .automatic)
                // The main chart sizes itself from what the fixed rows leave over.
                self.tableView.reloadSections(IndexSet(integer: Section.charts.rawValue), with: .none)
            }
            .store(in: &cancellables)

        // The high watch's card left Home on 28 November 2026, but then only the notification said
        // anything (Julia, 4 December 2026: "får kun push varsel fra høyvakt, inni appen er det
        // ingen banner?"). It is back as a banner while a suggestion waits, and for an hour after
        // the watch gave a dose, as the notification said.
        EveningWatchManager.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                // objectWillChange fires before the change; read it on the next turn.
                DispatchQueue.main.async {
                    self?.updateWatchItem()
                    self?.refreshHighWatchBanner()
                }
            }
            .store(in: &cancellables)
        highWatchBanner = Self.highWatchBanner()
        // An expired pod (Julia, 10 December 2026: a banner that gets the pod to stop beeping).
        PodExpiryManager.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.refreshPodExpiryBanner() }
            }
            .store(in: &cancellables)
        podExpiryBanner = PodExpiryManager.shared.banner()
        // The low watch's suggestion, in its own section above the evening watch.
        lowWatchSuggestion = LowWatchManager.shared.open
        LowWatchManager.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.updateWatchItem()
                    let open = LowWatchManager.shared.open
                    guard open != self.lowWatchSuggestion else { return }
                    self.lowWatchSuggestion = open
                    guard self.isViewLoaded else { return }
                    self.tableView.reloadSections(IndexSet(integer: Section.lowWatch.rawValue), with: .automatic)
                    self.tableView.reloadSections(IndexSet(integer: Section.charts.rawValue), with: .none)
                    self.updateScrollEnabled()
                }
            }
            .store(in: &cancellables)
        LowWatchManager.shared.$pendingEntryID
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] id in
                LowWatchManager.shared.pendingEntryID = nil
                self?.enterLowWatchCarbs(id)
            }
            .store(in: &cancellables)
        EveningWatchManager.shared.$pendingReviewID
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] id in
                EveningWatchManager.shared.pendingReviewID = nil
                self?.reviewEveningWatchSuggestion(id)
            }
            .store(in: &cancellables)

        alertMuter.$configuration
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .dropFirst()
            .sink { _ in
                self.refreshContext.update(with: .status)
                self.reloadData(animated: true)
            }
            .store(in: &cancellables)

        if let gestureRecognizer = charts.gestureRecognizer {
            tableView.addGestureRecognizer(gestureRecognizer)
        }

        tableView.estimatedRowHeight = 74

        // Estimate an initial value
        landscapeMode = Self.isCompactHeight

        addScenarioStepGestureRecognizers()

        // The cards sit on the grouped background, as on LoopFollow's Home.
        tableView.backgroundColor = .systemGroupedBackground

        configureHomeStatusModel()
        configurePumpManagerHUDViews()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()

        if !visible {
            refreshContext.formUnion(RefreshContext.all)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()

        updateScrollEnabled()
    }

    private var appearedOnce = false

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)

        navigationController?.setNavigationBarHidden(true, animated: animated)
        navigationController?.setToolbarHidden(false, animated: animated)
        
        updateToolbarItems()

        alertPermissionsChecker.checkNow()

        updateBolusProgress()

        onboardingManager.$isComplete
            .merge(with: onboardingManager.$isSuspended)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshContext.update(with: .status)
                self?.reloadData(animated: true)
                self?.updateToolbarItems()
            }
            .store(in: &cancellables)
    }

    override func viewDidAppear(_ animated: Bool) {

        super.viewDidAppear(animated)

        if !appearedOnce {
            appearedOnce = true
            DispatchQueue.main.async {
                self.log.debug("[reloadData] after HealthKit authorization")
                self.reloadData()
            }
        }

        onscreen = true

        deviceManager.analyticsServicesManager.didDisplayStatusScreen()

        deviceManager.checkDeliveryUncertaintyState()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)

        onscreen = false

        if presentedViewController == nil {
            navigationController?.setNavigationBarHidden(false, animated: animated)
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        updateTopContentInset()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        refreshContext.update(with: .size(size))

        maybeOpenDebugMenu()

        super.viewWillTransition(to: size, with: coordinator)
    }

    // MARK: - State

    // This reflects whether the application is active 
    override var active: Bool {
        didSet {
            hudView?.loopCompletionHUD.assertTimer(active)
            updateHUDActive()
        }
    }

    // This is similar to the visible property, but is set later, on viewDidAppear, to be
    // suitable for animations that should be seen in their entirety.
    var onscreen: Bool = false {
        didSet {
            updateHUDActive()
        }
    }

    private var bolusState: PumpManagerStatus.BolusState = .noBolus {
        didSet {
            if oldValue != bolusState {
                switch bolusState {
                case .inProgress(let dose):
                    guard case .inProgress = oldValue else {
                        // Bolus starting
                        bolusProgressReporter = deviceManager.pumpManager?.createBolusProgressReporter(reportingOn: DispatchQueue.main)
                        // If there is an existing bolus progressCell, update its dose values now in case the app is currently in the
                        // background as otherwise these values won't get initialized and can contain stale data from some earlier bolus.
                        if let progressCell = tableView.cellForRow(at: IndexPath(row: StatusRow.status.rawValue, section: Section.status.rawValue)) as? BolusProgressTableViewCell {
                            progressCell.totalUnits = dose.programmedUnits
                            progressCell.deliveredUnits = 0
                        }
                        break
                    }
                default:
                    break
                }
                refreshContext.update(with: .status)
                reloadData(animated: true)
            }
        }
    }

    private var bolusProgressReporter: DoseProgressReporter?

    private func updateBolusProgress() {
        if let cell = tableView.cellForRow(at: IndexPath(row: StatusRow.status.rawValue, section: Section.status.rawValue)) as? BolusProgressTableViewCell {
            cell.deliveredUnits = bolusProgressReporter?.progress.deliveredUnits
        }
    }

    private func updateHUDActive() {
        deviceManager.pumpManagerHUDProvider?.visible = active && onscreen
    }

    private lazy var carbsItem = makeToolbarItem(title: NSLocalizedString("Add Meal", comment: "The label of the carb entry button"), image: UIImage(named: "carbs"), tintColor: .carbTintColor, action: #selector(userTappedAddCarbs))
    private lazy var bolusItem = makeToolbarItem(title: NSLocalizedString("Bolus", comment: "The label of the bolus entry button"), image: UIImage(named: "bolus"), tintColor: .insulinTintColor, action: #selector(presentBolusScreen))
    private lazy var settingsItem = makeToolbarItem(title: NSLocalizedString("Settings", comment: "The label of the settings button"), image: UIImage(named: "settings"), tintColor: .secondaryLabel, action: #selector(onSettingsTapped))
    private lazy var preMealItem = makeToolbarItem(title: NSLocalizedString("Pre-Meal Targets", comment: "The label of the pre-meal mode toggle button"), image: UIImage.preMealImage(selected: false), tintColor: .carbTintColor, action: #selector(premealButtonTapped(_:)))
    /// In place of the insight, which moved to the settings (Julia, 28 December 2026): insulin
    /// needs in percent, for a while or until turned off.
    private lazy var insulinNeedItem = makeToolbarItem(title: InsulinNeed.name, image: UIImage(systemName: "percent"), tintColor: .systemPurple, action: #selector(presentInsulinNeed))
    private lazy var workoutItem = makeToolbarItem(title: NSLocalizedString("Workout Targets", comment: "The label of the workout mode toggle button"), image: UIImage.workoutImage(selected: false), tintColor: .glucoseTintColor, action: #selector(toggleWorkoutMode(_:)))
    /// In place of the workout presets, which were not used (Julia, 28 November 2026): the high
    /// and low watch, what they are doing and have done, and their settings.
    private lazy var watchItem = makeToolbarItem(title: NSLocalizedString("Watch", comment: "Title of the screen with the high and low watch, and its toolbar button"), image: UIImage(systemName: "binoculars"), tintColor: .glucoseTintColor, action: #selector(presentWatches))

    private func makeToolbarItem(title: String, image: UIImage?, tintColor: UIColor, action: Selector) -> UIBarButtonItem {
        let item = UIBarButtonItem(image: image, style: .plain, target: self, action: action)
        item.title = title
        item.tintColor = tintColor
        return item
    }

    private func setupToolbarItems() {
        func flexibleSpace() -> UIBarButtonItem {
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
        }

        if #available(iOS 26, *) {
            toolbarItems = [carbsItem, insulinNeedItem, bolusItem, watchItem, settingsItem]
        } else {
            toolbarItems = [
                carbsItem,
                flexibleSpace(),
                insulinNeedItem,
                flexibleSpace(),
                bolusItem,
                flexibleSpace(),
                watchItem,
                flexibleSpace(),
                settingsItem
            ]
        }
#if compiler(>=6.4)
        if #available(iOS 27, *) {
            for item in [carbsItem, insulinNeedItem, bolusItem, watchItem, settingsItem] {
                item.isPaddingRemoved = true
            }
            settingsItem.visibilityPriority = .high
        }
#endif
    }

    private func updateToolbarItems() {
        let isPumpOnboarded = onboardingManager.isComplete || deviceManager.pumpManager?.isOnboarded == true

        carbsItem.isEnabled = isPumpOnboarded
        bolusItem.isEnabled = isPumpOnboarded

        let preMealSelected = preMealMode == true && preMealModeAllowed
        updateToggleItem(preMealItem, image: UIImage.preMealImage(selected: preMealSelected), selected: preMealSelected, isEnabled: preMealModeAllowed)
        let workoutSelected = workoutMode == true && workoutModeAllowed
        updateToggleItem(workoutItem, image: UIImage.workoutImage(selected: workoutSelected), selected: workoutSelected, isEnabled: workoutModeAllowed)
        updateWatchItem()
        updateInsulinNeedItem()
    }

    /// The button is orange while an override is on or waits to start; the row above the chart
    /// says which and until when.
    private func updateInsulinNeedItem() {
        let current = InsulinNeed.current(deviceManager.loopManager.settings.scheduleOverride)
        insulinNeedItem.tintColor = current == nil ? .systemPurple : .systemOrange
        insulinNeedItem.accessibilityValue = current.map { "\(InsulinNeed.text($0.percent)) \($0.when())" }
    }

    /// A dot on the watch button while either watch has a suggestion waiting.
    private func updateWatchItem() {
        let waiting = EveningWatchManager.shared.card?.isSuggestion == true || LowWatchManager.shared.open != nil
        watchItem.image = UIImage(systemName: waiting ? "binoculars.fill" : "binoculars")
        watchItem.tintColor = waiting ? .systemOrange : .glucoseTintColor
        if #available(iOS 26, *) {
            watchItem.badge = waiting ? .indicator() : nil
        }
        watchItem.accessibilityValue = waiting ? NSLocalizedString("Suggestion waiting", comment: "Accessibility value of the watch button while a suggestion waits") : nil
    }

    private func updateToggleItem(_ item: UIBarButtonItem, image: UIImage?, selected: Bool, isEnabled: Bool) {
        item.image = image
        item.isEnabled = isEnabled
        if selected {
            item.accessibilityTraits.insert(.selected)
            item.accessibilityHint = NSLocalizedString("Disables", comment: "The action hint of the workout mode toggle button when enabled")
        } else {
            item.accessibilityTraits.remove(.selected)
            item.accessibilityHint = NSLocalizedString("Enables", comment: "The action hint of the workout mode toggle button when disabled")
        }
    }

    public var basalDeliveryState: PumpManagerStatus.BasalDeliveryState? = nil {
        didSet {
            if oldValue != basalDeliveryState {
                log.debug("New basalDeliveryState: %@", String(describing: basalDeliveryState))
                refreshContext.update(with: .status)
                reloadData(animated: true)
            }
        }
    }

    // Charts only, for compact height (an iPhone in landscape). Should not be updated outside of reloadData().
    private var landscapeMode = false

    // MARK: - Interactive glucose chart

    /// Data behind the interactive glucose chart and its overview strip. Held
    /// here rather than in the cells so pan/zoom survives cell reuse.
    private let bgChartModel = BGChartModel()

    /// Data behind the time-in-range summary.
    private let statsDisplayModel = StatsDisplayModel()

    /// What the cards at the top show: loop, glucose, sensor, pod and the four numbers.
    private let homeStatusModel = HomeStatusModel()

    /// Today's time in range, for the statistics card.
    private let timeInRangeModel = TimeInRangeModel()

    /// Measures the cards at the top, so the chart can take what is left of the screen.
    private lazy var homeHeaderSizingController = UIHostingController(rootView: HomeHeaderView(model: homeStatusModel, isForMeasuring: true))
    private lazy var homeStatsSizingController = UIHostingController(rootView: HomeStatsCard(model: timeInRangeModel))

    /// When the pod (or infusion set) was last changed and the sensor last started, for the tiles.
    private var lastPumpChange: Date?
    private var lastSensorStart: Date?
    private var currentInsulinOnBoard: Double?
    private var currentCarbsOnBoard: Double?

    /// The ported chart relies on SwiftUI APIs introduced in iOS 17
    /// (`MagnifyGesture`, `SectorMark`). Below that the screen keeps the
    /// original SwiftCharts layout, which shows the same information.
    private var interactiveChartAvailable: Bool {
        if #available(iOS 17.0, *) { return true }
        return false
    }

    /// Whether the Active Insulin / Insulin Delivery / Active Carbohydrates
    /// charts are expanded below the summary.
    private var chartDetailsExpanded = false

    // Each reload only refetches the stores its refresh context names, so the
    // interactive chart keeps the last result for the others and rebuilds from
    // all three every time.
    private var cachedChartGlucoseSamples: [StoredGlucoseSample] = []
    private var cachedChartDoseEntries: [DoseEntry] = []
    private var cachedChartCarbEntries: [StoredCarbEntry] = []
    /// When the pump (pod) and the sensor were changed, for the lines the chart draws there.
    private var cachedChartPumpChanges: [Date] = []
    private var cachedChartSensorChanges: [Date] = []

    private static var isCompactHeight: Bool {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.windows.contains { $0.isKeyWindow } }
            ?? scenes.first { $0.activationState == .foregroundActive }
            ?? scenes.first
        return scene?.traitCollection.verticalSizeClass == .compact
    }

    // With a vertical status bar there is no top safe area inset, so keep the first row clear of the display corners.
    private var cornerClearanceTopInset: CGFloat {
        guard #available(iOS 26.0, *), let window = view.window else { return 0 }
        return max(0, window.edgeInsets(for: .safeArea(cornerAdaptation: .vertical)).top - window.safeAreaInsets.top)
    }

    private var lastLoopError: Error?

    private var reloading = false

    private var refreshContext = RefreshContext.all

    private var shouldShowHUD: Bool {
        return !landscapeMode
    }

    private func updateTopContentInset() {
        let top = shouldShowBannerWarning ? 0 : cornerClearanceTopInset
        guard tableView.contentInset.top != top else { return }
        let wasAtTop = tableView.contentOffset.y <= -tableView.adjustedContentInset.top
        tableView.contentInset.top = top
        if wasAtTop {
            tableView.contentOffset.y = -tableView.adjustedContentInset.top
        }
    }

    private var shouldShowStatus: Bool {
        return !landscapeMode && statusRowMode.hasRow
    }

    override func glucoseUnitDidChange() {
        log.debug("[reloadData] for HealthKit unit preference change")
        refreshContext = RefreshContext.all
        updateChartGlucoseUnit()
    }

    /// The interactive chart works in mg/dL and formats at the point of
    /// display, so it needs to be told which unit to format in.
    private func updateChartGlucoseUnit() {
        if let unit = displayGlucosePreference?.unit {
            BGChartGlucoseDisplay.unit = unit
        }
    }
    
    private func registerCGMManager() {
        deviceManager.cgmManager?.removeStatusObserver(self)
        deviceManager.cgmManager?.addStatusObserver(self, queue: .main)
    }

    private func registerPumpManager() {
        basalDeliveryState = deviceManager.pumpManager?.status.basalDeliveryState
        bolusState = deviceManager.pumpManager?.status.bolusState ?? .noBolus
        deviceManager.pumpManager?.removeStatusObserver(self)
        deviceManager.pumpManager?.addStatusObserver(self, queue: .main)
    }
    
    private lazy var statusCharts = StatusChartsManager(colors: .primary, settings: .default, traitCollection: traitCollection)

    override func createChartsManager() -> ChartsManager {
        return statusCharts
    }

    private func updateChartDateRange() {
        // How far back should we show data? Use the screen size as a guide.
        let availableWidth = (refreshContext.newSize ?? tableView.bounds.size).width - charts.fixedHorizontalMargin

        let totalHours = floor(Double(availableWidth / LoopConstants.minimumChartWidthPerHour))
        let futureHours = ceil(deviceManager.doseStore.longestEffectDuration.hours)
        let historyHours = max(LoopConstants.statusChartMinimumHistoryDisplay.hours, totalHours - futureHours)

        let date = Date(timeIntervalSinceNow: -TimeInterval(hours: historyHours))
        let chartStartDate = Calendar.current.nextDate(after: date, matching: DateComponents(minute: 0), matchingPolicy: .strict, direction: .backward) ?? date
        if charts.startDate != chartStartDate {
            refreshContext.formUnion(RefreshContext.all)
        }
        charts.startDate = chartStartDate
        charts.maxEndDate = chartStartDate.addingTimeInterval(.hours(totalHours))
        charts.updateEndDate(charts.maxEndDate)
    }

    override func reloadData(animated: Bool = false) {
        dispatchPrecondition(condition: .onQueue(.main))

        guard view.window != nil else {
            return
        }

        // This should be kept up to date immediately
        hudView?.loopCompletionHUD.lastLoopCompleted = deviceManager.loopManager.lastLoopCompleted
        homeStatusModel.lastLoopCompleted = deviceManager.loopManager.lastLoopCompleted

        guard !reloading && !deviceManager.authorizationRequired else {
            return
        }

        updateChartDateRange()

        if case .bolusing = statusRowMode, bolusProgressReporter?.progress.isComplete == true {
            refreshContext.update(with: .status)
        }

        if visible && active {
            bolusProgressReporter?.addObserver(self)
        } else {
            bolusProgressReporter?.removeObserver(self)
        }

        guard active && visible && !refreshContext.isEmpty else {
            updateBannerRow(animated: animated)
            redrawCharts()
            return
        }

        log.debug("Reloading data with context: %@", String(describing: refreshContext))

        let currentContext = refreshContext
        var retryContext: Set<RefreshContext> = []
        refreshContext = []
        reloading = true

        let reloadGroup = DispatchGroup()
        var glucoseSamples: [StoredGlucoseSample]?
        var predictedGlucoseValues: [GlucoseValue]?
        var iobValues: [InsulinValue]?
        var doseEntries: [DoseEntry]?
        var pumpChanges: [Date]?
        var sensorChanges: [Date]?
        var latestPumpChange: Date?
        var latestSensorStart: Date?
        var totalDelivery: Double?
        var cobValues: [CarbValue]?
        var carbsOnBoard: HKQuantity?
        var insulinOnBoard: Double?
        var carbEntries: [StoredCarbEntry]?
        let startDate = charts.startDate
        // The interactive chart can be panned back further than the legacy
        // charts show, and the statistics summarise a full day, so glucose and
        // dose history are fetched over the wider of the two windows and
        // narrowed again for the legacy charts.
        let now = Date()
        // The yesterday overlay needs a further day of readings behind the
        // chart's own window.
        let chartHistoryHours = BGChartSettings.shared.historyHours + (BGChartSettings.shared.showYesterdayLine ? 24 : 0)
        // Today's time in range counts from midnight.
        let interactiveChartStartDate = min(now.addingTimeInterval(-chartHistoryHours * 3600), Calendar.current.startOfDay(for: now))
        let dataStartDate = interactiveChartAvailable ? min(startDate, interactiveChartStartDate) : startDate
        let basalDeliveryState = self.basalDeliveryState
        let automaticDosingEnabled = automaticDosingStatus.automaticDosingEnabled

        // TODO: Don't always assume currentContext.contains(.status)
        reloadGroup.enter()
        deviceManager.loopManager.getLoopState { (manager, state) -> Void in
            predictedGlucoseValues = state.predictedGlucoseIncludingPendingInsulin ?? []

            // Retry this refresh again if predicted glucose isn't available
            if state.predictedGlucose == nil {
                retryContext.update(with: .status)
            }

            /// Update the status HUDs immediately
            let lastLoopError = state.error

            // Net basal rate HUD
            let netBasal: NetBasal?
            if let basalSchedule = manager.basalRateScheduleApplyingOverrideHistory {
                netBasal = basalDeliveryState?.getNetBasal(basalSchedule: basalSchedule, settings: manager.settings)
            } else {
                netBasal = nil
            }
            self.log.debug("Update net basal to %{public}@", String(describing: netBasal))
            let currentBasalRate = Self.currentBasalRate(deliveryState: basalDeliveryState,
                                                         schedule: manager.basalRateScheduleApplyingOverrideHistory,
                                                         at: now)

            DispatchQueue.main.async {
                self.lastLoopError = lastLoopError
                self.homeStatusModel.basalRateText = currentBasalRate.map(Self.basalRateText(_:))

                if let netBasal = netBasal {
                    self.hudView?.pumpStatusHUD.basalRateHUD.setNetBasalRate(netBasal.rate, percent: netBasal.percent, at: netBasal.start)
                }
            }

            if currentContext.contains(.carbs), self.interactiveChartAvailable {
                reloadGroup.enter()
                self.deviceManager.carbStore.getCarbEntries(start: dataStartDate, end: nil) { result in
                    switch result {
                    case .failure(let error):
                        self.log.error("CarbStore failed to get carb entries: %{public}@", String(describing: error))
                        retryContext.update(with: .carbs)
                        carbEntries = []
                    case .success(let entries):
                        carbEntries = entries
                    }
                    reloadGroup.leave()
                }
            }

            if currentContext.contains(.carbs) {
                reloadGroup.enter()
                self.deviceManager.carbStore.getCarbsOnBoardValues(start: startDate, end: nil, effectVelocities: state.insulinCounteractionEffects) { (result) in
                    switch result {
                    case .failure(let error):
                        self.log.error("CarbStore failed to get carbs on board values: %{public}@", String(describing: error))
                        retryContext.update(with: .carbs)
                        cobValues = []
                    case .success(let values):
                        cobValues = values
                    }
                    reloadGroup.leave()
                }
            }
            // always check for cob
            carbsOnBoard = state.carbsOnBoard?.quantity
            insulinOnBoard = state.insulinOnBoard?.value

            reloadGroup.leave()
        }

        if currentContext.contains(.glucose) {
            reloadGroup.enter()
            deviceManager.glucoseStore.getGlucoseSamples(start: dataStartDate, end: nil) { (result) -> Void in
                switch result {
                case .failure(let error):
                    self.log.error("Failure getting glucose samples: %{public}@", String(describing: error))
                    glucoseSamples = nil
                case .success(let samples):
                    glucoseSamples = samples
                }
                reloadGroup.leave()
            }
        }

        if currentContext.contains(.insulin) {
            reloadGroup.enter()
            deviceManager.doseStore.getInsulinOnBoardValues(start: startDate, end: nil, basalDosingEnd: nil) { (result) -> Void in
                switch result {
                case .failure(let error):
                    self.log.error("DoseStore failed to get insulin on board values: %{public}@", String(describing: error))
                    retryContext.update(with: .insulin)
                    iobValues = []
                case .success(let values):
                    iobValues = values
                }
                reloadGroup.leave()
            }

            reloadGroup.enter()
            deviceManager.doseStore.getNormalizedDoseEntries(start: dataStartDate, end: nil) { (result) -> Void in
                switch result {
                case .failure(let error):
                    self.log.error("DoseStore failed to get normalized dose entries: %{public}@", String(describing: error))
                    retryContext.update(with: .insulin)
                    doseEntries = []
                case .success(let doses):
                    doseEntries = doses
                }
                reloadGroup.leave()
            }

            if interactiveChartAvailable {
                // Pump and sensor changes, for the lines the chart draws at them and for the
                // time left on the pod and sensor tiles. A pod lasts at most 80 hours, so four
                // days back always finds the one in use.
                reloadGroup.enter()
                deviceManager.doseStore.getPumpEventValues(since: min(dataStartDate, now.addingTimeInterval(-.hours(96)))) { (result) -> Void in
                    if case .success(let events) = result {
                        let changes = events.compactMap { event -> Date? in
                            if case .replaceComponent = event.type { return event.date }
                            return nil
                        }
                        pumpChanges = changes.filter { $0 >= dataStartDate }
                        latestPumpChange = changes.max()
                    }
                    reloadGroup.leave()
                }

                reloadGroup.enter()
                deviceManager.cgmEventStore.executeCgmEventQuery(fromQueryAnchor: nil) { (result) -> Void in
                    if case .success(_, let events) = result {
                        let starts = events.filter { $0.type == .sensorStart }.map(\.date)
                        sensorChanges = starts.filter { $0 >= dataStartDate }
                        latestSensorStart = starts.max()
                    }
                    reloadGroup.leave()
                }
            }

            reloadGroup.enter()
            deviceManager.doseStore.getTotalUnitsDelivered(since: Calendar.current.startOfDay(for: Date())) { (result) in
                switch result {
                case .failure:
                    retryContext.update(with: .insulin)
                    totalDelivery = nil
                case .success(let total):
                    totalDelivery = total.value
                }

                reloadGroup.leave()
            }
        }

        updatePresetModeAvailability(automaticDosingEnabled: automaticDosingEnabled)

        if deviceManager.loopManager.settings.preMealTargetRange == nil {
            preMealMode = nil
        } else {
            preMealMode = deviceManager.loopManager.settings.preMealTargetEnabled()
        }

        if !FeatureFlags.sensitivityOverridesEnabled, deviceManager.loopManager.settings.legacyWorkoutTargetRange == nil {
            workoutMode = nil
        } else {
            workoutMode = deviceManager.loopManager.settings.nonPreMealOverrideEnabled()
        }

        reloadGroup.notify(queue: .main) {
            /// Update the chart data

            // Glucose
            if let glucoseSamples = glucoseSamples {
                // The fetch may reach back further than the legacy chart's
                // domain; hand it only what it draws.
                self.statusCharts.setGlucoseValues(glucoseSamples.filter { $0.startDate >= startDate })
            }
            if (automaticDosingEnabled || !FeatureFlags.simpleBolusCalculatorEnabled), let predictedGlucoseValues = predictedGlucoseValues {
                self.statusCharts.setPredictedGlucoseValues(predictedGlucoseValues)
            } else {
                self.statusCharts.setPredictedGlucoseValues([])
            }
            if !FeatureFlags.predictedGlucoseChartClampEnabled,
                let lastPoint = self.statusCharts.glucose.predictedGlucosePoints.last?.y
            {
                self.eventualGlucoseDescription = String(describing: lastPoint)
            } else {
                // if the predicted glucose values are clamped, the eventually glucose description should not be displayed, since it may not align with what is being charted.
                self.eventualGlucoseDescription = nil
            }
            if currentContext.contains(.targets) {
                self.statusCharts.targetGlucoseSchedule = self.deviceManager.loopManager.settings.glucoseTargetRangeSchedule
                self.statusCharts.preMealOverride = self.deviceManager.loopManager.settings.preMealOverride
                self.statusCharts.scheduleOverride = self.deviceManager.loopManager.settings.scheduleOverride
            }
            if self.statusCharts.scheduleOverride?.hasFinished() == true {
                self.statusCharts.scheduleOverride = nil
            }

            let charts = self.statusCharts

            // Active Insulin
            if let iobValues = iobValues {
                charts.setIOBValues(iobValues)
            }

            // Show the larger of the value either before or after the current date
            if let maxValue = charts.iob.iobPoints.allElementsAdjacent(to: Date()).max(by: {
                return $0.y.scalar < $1.y.scalar
            }) {
                self.currentIOBDescription = String(describing: maxValue.y)
            } else {
                self.currentIOBDescription = nil
            }

            // Insulin Delivery
            if let doseEntries = doseEntries {
                charts.setDoseEntries(doseEntries.filter { $0.endDate >= startDate })
            }
            if let totalDelivery = totalDelivery {
                self.totalDelivery = totalDelivery
            }

            // Active Carbohydrates
            if let cobValues = cobValues {
                charts.setCOBValues(cobValues)
            }
            if let index = charts.cob.cobPoints.closestIndex(priorTo: Date()) {
                self.currentCOBDescription = String(describing: charts.cob.cobPoints[index].y)
            } else if let carbsOnBoard = carbsOnBoard {
                self.currentCOBDescription = self.carbFormatter.string(from: carbsOnBoard)
            } else {
                self.currentCOBDescription = nil
            }

            if self.interactiveChartAvailable {
                if let glucoseSamples = glucoseSamples {
                    self.cachedChartGlucoseSamples = glucoseSamples
                }
                if let doseEntries = doseEntries {
                    self.cachedChartDoseEntries = doseEntries
                }
                if let carbEntries = carbEntries {
                    self.cachedChartCarbEntries = carbEntries
                }
                if let pumpChanges = pumpChanges {
                    self.cachedChartPumpChanges = pumpChanges
                }
                if let sensorChanges = sensorChanges {
                    self.cachedChartSensorChanges = sensorChanges
                }
                if pumpChanges != nil {
                    self.lastPumpChange = latestPumpChange
                }
                if sensorChanges != nil {
                    self.lastSensorStart = latestSensorStart
                }
                self.updateInteractiveChart(
                    predictedGlucoseValues: predictedGlucoseValues ?? [],
                    now: now
                )
            }

            // What Loop dosed from in its last run, as the dosing screens show it.
            self.currentInsulinOnBoard = insulinOnBoard
            if let cobValues = cobValues, let index = cobValues.closestIndex(priorTo: now) {
                self.currentCarbsOnBoard = cobValues[index].quantity.doubleValue(for: .gram())
            } else if let carbsOnBoard = carbsOnBoard {
                self.currentCarbsOnBoard = carbsOnBoard.doubleValue(for: .gram())
            }
            let showsForecast = automaticDosingEnabled || !FeatureFlags.simpleBolusCalculatorEnabled
            self.updateHomeStatus(eventualGlucose: showsForecast ? predictedGlucoseValues?.last : nil)

            self.tableView.beginUpdates()
            if let hudView = self.hudView {
                // CGM Status
                if let glucose = self.deviceManager.glucoseStore.latestGlucose {
                    let unit = self.statusCharts.glucose.glucoseUnit
                    hudView.cgmStatusHUD.setGlucoseQuantity(glucose.quantity.doubleValue(for: unit),
                                                            at: glucose.startDate,
                                                            unit: unit,
                                                            staleGlucoseAge: LoopCoreConstants.inputDataRecencyInterval,
                                                            glucoseDisplay: self.deviceManager.glucoseDisplay(for: glucose),
                                                            wasUserEntered: glucose.wasUserEntered,
                                                            isDisplayOnly: glucose.isDisplayOnly)
                }
                hudView.cgmStatusHUD.presentStatusHighlight(self.deviceManager.cgmStatusHighlight)
                hudView.cgmStatusHUD.presentStatusBadge(self.deviceManager.cgmStatusBadge)
                hudView.cgmStatusHUD.lifecycleProgress = self.deviceManager.cgmLifecycleProgress

                // Pump Status
                hudView.pumpStatusHUD.presentStatusHighlight(self.deviceManager.pumpStatusHighlight)
                hudView.pumpStatusHUD.presentStatusBadge(self.deviceManager.pumpStatusBadge)
                hudView.pumpStatusHUD.lifecycleProgress = self.deviceManager.pumpLifecycleProgress
            }

            // Show/hide the table view rows
            let statusRowMode = self.determineStatusRowMode()

            self.updateBannerAndHUDandStatusRows(statusRowMode: statusRowMode, newSize: currentContext.newSize, animated: animated)

            self.redrawCharts()

            self.tableView.endUpdates()

            self.reloading = false
            let reloadNow = !self.refreshContext.isEmpty
            self.refreshContext.formUnion(retryContext)

            // Trigger a reload if new context exists.
            if reloadNow {
                self.log.debug("[reloadData] due to context change during previous reload")
                self.reloadData()
            }
        }
    }

    private enum Section: Int, CaseIterable {
        case alertWarning
        case hud
        case status
        /// The low watch: fast carbs to enter or decline. The high watch has no card here: it
        /// is behind the watch button in the toolbar.
        case lowWatch
        /// An expired pod that still delivers: how long it works, and a button that stops its beeping.
        case podExpiry
        /// The high watch: an open suggestion of insulin, or the dose it gave in the last hour.
        case highWatch
        case charts
        /// Outcome of the last manual bolus, shown while it is in flight and after it failed.
        /// Last on purpose: it sits under the statistics rather than pushing the glucose chart
        /// down the screen.
        case bolusRecovery
    }

    // MARK: - Chart Section Data

    private enum ChartRow {
        /// The glucose chart: interactive on iOS 17+, the original SwiftCharts
        /// predicted-glucose chart below that.
        case glucose
        /// The small overview strip under the main chart.
        case glucoseOverview
        /// Time-in-range summary.
        case stats
        /// Disclosure row that expands the details below.
        case detailsHeader
        /// Navigates to the predicted-glucose breakdown. On iOS 16 that screen
        /// is reached by tapping the glucose chart; the interactive chart uses
        /// taps for mark selection, so it gets a row of its own.
        case prediction
        case iob
        case dose
        case cob
    }

    /// Chart rows in display order, honouring the small-graph and statistics
    /// settings and whether the details section is expanded. On iOS 16 this is
    /// the original four-chart list.
    private var visibleChartRows: [ChartRow] {
        guard interactiveChartAvailable else {
            return [.glucose, .iob, .dose, .cob]
        }

        // The small overview chart sits in the chart's card rather than in a row of its own.
        var rows: [ChartRow] = [.glucose]
        let settings = BGChartSettings.shared
        if settings.showStats {
            rows.append(.stats)
        }
        rows.append(.detailsHeader)
        if chartDetailsExpanded {
            if automaticDosingStatus.automaticDosingEnabled || !FeatureFlags.simpleBolusCalculatorEnabled {
                rows.append(.prediction)
            }
            rows.append(contentsOf: [.iob, .dose, .cob])
        }
        return rows
    }

    // Estimates used to size the main chart so a collapsed screen fills once
    // and does not scroll. They only need to be close: the main chart absorbs
    // any slack, and `updateScrollEnabled()` re-enables scrolling if the
    // content does end up taller than the screen.
    private static let minimumMainChartHeight: CGFloat = 180
    private static let smallChartRowHeight: CGFloat = 60
    /// Julia (28 November 2026): everything down to the statistics fits above the toolbar
    /// without scrolling; "Insulin & Carbohydrates" and what is under it may sit below. The chart
    /// takes what is left, and only scrolls the screen below this (very large text, or a card
    /// from the low watch on a small phone). On 26 November it kept at least 230 pt, which put
    /// the statistics under the toolbar.
    private static let minimumMainChartInCardHeight: CGFloat = 130
    /// The chart card's title row with the 3/6/12/24 h control, and its padding.
    private static let chartCardHeaderHeight: CGFloat = 40
    private static let statsRowHeight: CGFloat = 100
    private static let detailsHeaderRowHeight: CGFloat = 44
    private static let statusRowEstimatedHeight: CGFloat = 54
    private static let bannerRowEstimatedHeight: CGFloat = 74
    private static let lowWatchRowEstimatedHeight: CGFloat = 190
    private static let podExpiryRowEstimatedHeight: CGFloat = 190

    /// Rows whose content is text grow with the text size chosen in iOS Settings, so a
    /// larger setting makes the row taller instead of clipping what is in it. The main
    /// chart gives up the difference, which is what it is there for.
    private func fixedChartRowHeight(_ row: ChartRow) -> CGFloat {
        switch row {
        case .glucoseOverview:
            return Self.smallChartRowHeight
        case .stats:
            return homeStatsHeight
        case .detailsHeader, .prediction:
            return UIFontMetrics(forTextStyle: .body).scaledValue(for: Self.detailsHeaderRowHeight) + 2 * HomeLayout.verticalMargin
        case .glucose, .iob, .dose, .cob:
            return 0
        }
    }

    private func toggleChartDetails() {
        chartDetailsExpanded.toggle()
        tableView.reloadSections(IndexSet(integer: Section.charts.rawValue), with: .automatic)
        updateScrollEnabled()
    }

    /// The status screen is meant to sit still, the way LoopFollow's overview
    /// does, so the chart's own pan gesture never competes with the table's.
    /// Scrolling comes back only when the content genuinely overflows.
    private func updateScrollEnabled() {
        guard interactiveChartAvailable else {
            tableView.isScrollEnabled = true
            return
        }
        let visibleHeight = tableView.bounds.height - tableView.adjustedContentInset.top - tableView.adjustedContentInset.bottom
        tableView.isScrollEnabled = tableView.contentSize.height > visibleHeight + 1
    }

    /// Simple disclosure row inside the details section.
    private class ChartDetailsNavigationCell: UITableViewCell {
        var title: String = ""

        override func updateConfiguration(using state: UICellConfigurationState) {
            super.updateConfiguration(using: state)

            var contentConfig = defaultContentConfiguration().updated(for: state)
            contentConfig.text = title
            contentConfig.textProperties.font = .preferredFont(forTextStyle: .body)
            contentConfig.image = UIImage(systemName: "chevron.forward")
            contentConfig.imageProperties.tintColor = .tertiaryLabel
            contentConfig.imageProperties.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .caption1, scale: .medium)
            contentConfiguration = contentConfig
            applyHomeCardBackground()
        }
    }

    private static let bgChartCellIdentifier = "BGChartTableViewCell"
    private static let glucoseStatsCellIdentifier = "GlucoseStatsTableViewCell"

    /// Disclosure row heading the Active Insulin / Insulin Delivery / Active
    /// Carbohydrates charts.
    private class ChartDetailsHeaderCell: UITableViewCell {
        var isExpanded = false

        override func updateConfiguration(using state: UICellConfigurationState) {
            super.updateConfiguration(using: state)

            var contentConfig = defaultContentConfiguration().updated(for: state)
            contentConfig.text = NSLocalizedString("Insulin & Carbohydrates", comment: "Title of the collapsible section holding the active insulin, insulin delivery and active carbohydrate charts")
            contentConfig.textProperties.font = .preferredFont(forTextStyle: .subheadline)
            contentConfig.textProperties.color = .secondaryLabel
            contentConfig.image = UIImage(systemName: isExpanded ? "chevron.down" : "chevron.right")
            contentConfig.imageProperties.tintColor = .secondaryLabel
            contentConfig.imageProperties.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .caption1)
            contentConfiguration = contentConfig
            applyHomeCardBackground()
        }
    }

    // MARK: Glucose

    private var eventualGlucoseDescription: String?

    // MARK: IOB

    private var currentIOBDescription: String?

    // MARK: Dose

    private var totalDelivery: Double?

    // MARK: COB

    private var currentCOBDescription: String?

    // MARK: - Loop Status Section Data

    private enum StatusRow: Int, CaseIterable {
        case status = 0
    }

    private enum StatusRowMode {
        case hidden
        case scheduleOverrideEnabled(TemporaryScheduleOverride)
        case enactingBolus
        case bolusing(dose: DoseEntry)
        case cancelingBolus
        case pumpSuspended(resuming: Bool)
        case onboardingSuspended
        case recommendManualGlucoseEntry

        var hasRow: Bool {
            switch self {
            case .hidden:
                return false
            default:
                return true
            }
        }
    }

    private var statusRowMode = StatusRowMode.hidden

    private func determineStatusRowMode() -> StatusRowMode {
        let statusRowMode: StatusRowMode

        if case .initiating = bolusState {
            statusRowMode = .enactingBolus
        } else if case .canceling = bolusState {
            statusRowMode = .cancelingBolus
        } else if case .suspended = basalDeliveryState {
            statusRowMode = .pumpSuspended(resuming: false)
        } else if case .resuming = basalDeliveryState {
            statusRowMode = .pumpSuspended(resuming: true)
        } else if case .inProgress(let dose) = bolusState, dose.endDate.timeIntervalSinceNow > 0 {
            statusRowMode = .bolusing(dose: dose)
        } else if !onboardingManager.isComplete, deviceManager.pumpManager?.isOnboarded == true {
            statusRowMode = .onboardingSuspended
        } else if onboardingManager.isComplete, deviceManager.isGlucoseValueStale {
            statusRowMode = .recommendManualGlucoseEntry
        } else if let scheduleOverride = deviceManager.loopManager.settings.scheduleOverride,
            !scheduleOverride.hasFinished()
        {
            statusRowMode = .scheduleOverrideEnabled(scheduleOverride)
        } else if let premealOverride = deviceManager.loopManager.settings.preMealOverride,
            !premealOverride.hasFinished()
        {
            statusRowMode = .scheduleOverrideEnabled(premealOverride)
        } else {
            statusRowMode = .hidden
        }

        return statusRowMode
    }

    /// What the bolus-recovery section is currently showing.
    ///
    /// Deliberately a snapshot rather than a read straight through to
    /// `deviceManager.manualBolusRecovery.attempt`: that value changes whenever a bolus
    /// starts or finishes, on whatever turn of the run loop the pump replies on, and a
    /// UITableView aborts the app if a row count it has already been given changes without
    /// an accompanying update ("invalid batch updates" — any later reload, from any source,
    /// is the one that crashes). This only changes in the same turn as the reload that
    /// tells the table about it, so the data source and the table never disagree.
    private var bolusRecoveryAttempt: ManualBolusRecovery.Attempt?

    /// The low watch's open suggestion, a snapshot for the same reason.
    private var lowWatchSuggestion: LowWatchAction?
    /// The high watch's banner: an open suggestion, the whole evening while it doses by itself
    /// (with what it has given), or a dose it gave in the last hour.
    private var highWatchBanner: EveningWatchCardContent?

    private static func highWatchBanner(now: Date = Date()) -> EveningWatchCardContent? {
        guard let card = EveningWatchManager.shared.card else { return nil }
        return card.showsOnHome(at: now) ? card : nil
    }

    /// An expired pod that still delivers; nil otherwise.
    private var podExpiryBanner: PodExpiryBanner?

    private func refreshPodExpiryBanner() {
        PodExpiryManager.shared.refresh()
        let banner = PodExpiryManager.shared.banner()
        guard banner != podExpiryBanner else { return }
        podExpiryBanner = banner
        guard isViewLoaded else { return }
        tableView.reloadSections(IndexSet(integer: Section.podExpiry.rawValue), with: .automatic)
        tableView.reloadSections(IndexSet(integer: Section.charts.rawValue), with: .none)
        updateScrollEnabled()
    }

    private func refreshHighWatchBanner() {
        let banner = Self.highWatchBanner()
        guard banner != highWatchBanner else { return }
        highWatchBanner = banner
        guard isViewLoaded else { return }
        tableView.reloadSections(IndexSet(integer: Section.highWatch.rawValue), with: .automatic)
        tableView.reloadSections(IndexSet(integer: Section.charts.rawValue), with: .none)
        updateScrollEnabled()
    }

    private var shouldShowBannerWarning: Bool {
        alertPermissionsChecker.showWarning || alertMuter.configuration.shouldMute
    }

    private func updateBannerRow(animated: Bool) {
        let warningWasVisible = tableView.numberOfRows(inSection: Section.alertWarning.rawValue) != 0
        if !shouldShowBannerWarning && warningWasVisible {
            tableView.deleteRows(at: [IndexPath(row: 0, section: Section.alertWarning.rawValue)], with: animated ? .top : .none)
        } else if shouldShowBannerWarning && !warningWasVisible {
            tableView.insertRows(at: [IndexPath(row: 0, section: Section.alertWarning.rawValue)], with: animated ? .top : .none)
        } else if warningWasVisible {
            tableView.reloadRows(at: [IndexPath(row: 0, section: Section.alertWarning.rawValue)], with: .none)
        }
        updateTopContentInset()
    }

    private func updateBannerAndHUDandStatusRows(statusRowMode: StatusRowMode, newSize: CGSize?, animated: Bool) {
        let hudWasVisible = self.shouldShowHUD
        let statusWasVisible = self.shouldShowStatus

        let oldStatusRowMode = self.statusRowMode

        self.statusRowMode = statusRowMode

        if newSize != nil {
            landscapeMode = traitCollection.verticalSizeClass == .compact
        }

        let hudIsVisible = self.shouldShowHUD
        let statusIsVisible = self.shouldShowStatus

        hudView?.cgmStatusHUD?.isVisible = hudIsVisible

        tableView.beginUpdates()
        
        updateBannerRow(animated: animated)

        switch (hudWasVisible, hudIsVisible) {
        case (false, true):
            tableView.insertRows(at: [IndexPath(row: 0, section: Section.hud.rawValue)], with: animated ? .top : .none)
        case (true, false):
            tableView.deleteRows(at: [IndexPath(row: 0, section: Section.hud.rawValue)], with: animated ? .top : .none)
        default:
            break
        }

        let statusIndexPath = IndexPath(row: StatusRow.status.rawValue, section: Section.status.rawValue)

        switch (statusWasVisible, statusIsVisible) {
        case (true, true):
            switch (oldStatusRowMode, self.statusRowMode) {
            case (.enactingBolus, .enactingBolus):
                break
            case (.bolusing(let oldDose), .bolusing(let newDose)):
                if oldDose.syncIdentifier != newDose.syncIdentifier {
                    tableView.reloadRows(at: [statusIndexPath], with: animated ? .fade : .none)
                }
            case (.pumpSuspended(resuming: let wasResuming), .pumpSuspended(resuming: let isResuming)):
                if isResuming != wasResuming {
                    tableView.reloadRows(at: [statusIndexPath], with: animated ? .fade : .none)
                }
            default:
                tableView.reloadRows(at: [statusIndexPath], with: animated ? .fade : .none)
            }
        case (false, true):
            tableView.insertRows(at: [statusIndexPath], with: animated ? .bottom : .none)
        case (true, false):
            tableView.deleteRows(at: [statusIndexPath], with: animated ? .top : .none)
        default:
            break
        }

        tableView.endUpdates()
    }

    /// Rebuilds the interactive chart and the statistics summary from the
    /// cached store results plus the settings in force right now.
    private func updateInteractiveChart(predictedGlucoseValues: [GlucoseValue], now: Date) {
        // Loop learns the user's preferred unit asynchronously, so re-read it
        // here rather than relying on having been told when it changed.
        updateChartGlucoseUnit()

        let loopSettings = deviceManager.loopManager.settings

        var data = BGChartData()
        data.glucoseSamples = cachedChartGlucoseSamples
        data.predictedGlucose = predictedGlucoseValues
        data.doseEntries = cachedChartDoseEntries
        data.carbEntries = cachedChartCarbEntries
        data.basalSchedule = loopSettings.basalRateSchedule
        data.targetRangeSchedule = loopSettings.glucoseTargetRangeSchedule
        data.overrides = recentOverrides(relativeTo: now)
        data.predictionEnd = predictedGlucoseValues.last?.startDate
        data.pumpChanges = cachedChartPumpChanges
        data.sensorChanges = cachedChartSensorChanges

        if BGChartSettings.shared.showYesterdayLine {
            let dayAgo = now.addingTimeInterval(-.hours(24))
            let twoDaysAgo = now.addingTimeInterval(-.hours(48))
            data.yesterdayGlucose = cachedChartGlucoseSamples
                .filter { $0.startDate >= twoDaysAgo && $0.startDate < dayAgo }
                .map { (
                    date: $0.startDate.addingTimeInterval(.hours(24)),
                    valueMGDL: $0.quantity.doubleValue(for: .milligramsPerDeciliter)
                ) }
        }

        bgChartModel.update(with: data, now: now)

        updateGlucoseStats(now: now)
    }

    /// Every override overlapping the chart window: the recorded history plus
    /// whatever is enabled right now, which may not have been recorded yet.
    private func recentOverrides(relativeTo date: Date) -> [TemporaryScheduleOverride] {
        var overrides = deviceManager.loopManager.overrideHistory.getEvents(relativeTo: date).filter {
            if case .deleted = $0.actualEnd { return false }
            return true
        }

        for active in [deviceManager.loopManager.settings.scheduleOverride,
                       deviceManager.loopManager.settings.preMealOverride] {
            guard let active, !active.hasFinished(relativeTo: date) else { continue }
            if !overrides.contains(where: { $0.syncIdentifier == active.syncIdentifier }) {
                overrides.append(active)
            }
        }

        return overrides
    }

    /// Time in range over the last 24 hours, counted against the same thresholds the
    /// chart shades and colours by — the in-range range, not the correction range.
    private func updateGlucoseStats(now: Date) {
        // With each new reading: the high watch's banner for a dose goes after an hour. On the
        // next turn, so it never reloads rows in the middle of another update.
        DispatchQueue.main.async { [weak self] in
            self?.refreshHighWatchBanner()
            self?.refreshPodExpiryBanner()
        }
        let windowStart = now.addingTimeInterval(-.hours(24))
        let samples = cachedChartGlucoseSamples.filter { $0.startDate >= windowStart }

        let stats = GlucoseStats(
            samples: samples,
            low: BGChartSettings.shared.inRangeLowMGDL,
            high: BGChartSettings.shared.inRangeHighMGDL
        )
        statsDisplayModel.update(
            with: stats,
            useGMI: BGChartSettings.shared.useGMI,
            useCoefficientOfVariation: BGChartSettings.shared.useCoefficientOfVariation
        )

        // The card on the screen counts today, from midnight, in plain words.
        let midnight = Calendar.current.startOfDay(for: now)
        let todayStats = GlucoseStats(
            samples: cachedChartGlucoseSamples.filter { $0.startDate >= midnight },
            low: BGChartSettings.shared.inRangeLowMGDL,
            high: BGChartSettings.shared.inRangeHighMGDL
        )
        let summary = TimeInRangeSummary(stats: todayStats, periodSeconds: now.timeIntervalSince(midnight))
        if timeInRangeModel.today != summary {
            timeInRangeModel.today = summary
        }
        // And the last 24 hours, as LoopFollow counts by default; the card toggles between them.
        let daySummary = TimeInRangeSummary(stats: stats, periodSeconds: .hours(24))
        if timeInRangeModel.last24Hours != daySummary {
            timeInRangeModel.last24Hours = daySummary
        }
    }

    private func redrawCharts() {
        tableView.beginUpdates()
        charts.prerender()
        for case let cell as ChartTableViewCell in tableView.visibleCells {
            cell.reloadChart()

            if let indexPath = tableView.indexPath(for: cell) {
                self.tableView(tableView, updateSubtitleFor: cell, at: indexPath)
            }
        }
        tableView.endUpdates()
    }

    // MARK: - Toolbar data

    private var preMealMode: Bool? = nil {
        didSet {
            guard oldValue != preMealMode else {
                return
            }
            updatePresetModeAvailability(automaticDosingEnabled: automaticDosingStatus.automaticDosingEnabled)
        }
    }
    private lazy var preMealModeAllowed: Bool = {
        onboardingManager.isComplete &&
                (automaticDosingStatus.automaticDosingEnabled || !FeatureFlags.simpleBolusCalculatorEnabled)
                && deviceManager.loopManager.settings.preMealTargetRange != nil
    }()

    private func updatePresetModeAvailability(automaticDosingEnabled: Bool) {
        preMealModeAllowed = onboardingManager.isComplete &&
                (automaticDosingEnabled || !FeatureFlags.simpleBolusCalculatorEnabled)
                && deviceManager.loopManager.settings.preMealTargetRange != nil
        workoutModeAllowed = onboardingManager.isComplete && workoutMode != nil
        updateToolbarItems()
    }

    private var workoutMode: Bool? = nil {
        didSet {
            guard oldValue != workoutMode else {
                return
            }
            workoutModeAllowed = workoutMode != nil && onboardingManager.isComplete
            updateToolbarItems()
        }
    }
    private lazy var workoutModeAllowed: Bool = {
        workoutMode != nil && onboardingManager.isComplete
    }()

    // MARK: - Table view data source

    override func numberOfSections(in tableView: UITableView) -> Int {
        return Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section)! {
        case .bolusRecovery:
            return bolusRecoveryAttempt != nil ? 1 : 0
        case .lowWatch:
            return lowWatchSuggestion != nil ? 1 : 0
        case .highWatch:
            return highWatchBanner != nil ? 1 : 0
        case .podExpiry:
            return podExpiryBanner != nil ? 1 : 0
        case .alertWarning:
            return shouldShowBannerWarning ? 1 : 0
        case .hud:
            return shouldShowHUD ? 1 : 0
        case .charts:
            return visibleChartRows.count
        case .status:
            return shouldShowStatus ? StatusRow.allCases.count : 0
        }
    }

    private class AlertPermissionsDisabledWarningCell: UITableViewCell {
        var fullBleedTopInset: CGFloat?

        override func updateConfiguration(using state: UICellConfigurationState) {
            super.updateConfiguration(using: state)

            let adjustViewForNarrowDisplay = bounds.width < 350

            var contentConfig = defaultContentConfiguration().updated(for: state)
            let titleImageAttachment = NSTextAttachment()
            titleImageAttachment.image = UIImage(systemName: "exclamationmark.triangle.fill")?.withTintColor(.white)
            let title = NSMutableAttributedString(string: NSLocalizedString(" Safety Notifications are OFF", comment: "Warning text for when Notifications or Critical Alerts Permissions is disabled"))
            let titleWithImage = NSMutableAttributedString(attachment: titleImageAttachment)
            titleWithImage.append(title)
            contentConfig.attributedText = titleWithImage
            contentConfig.textProperties.color = .white
            contentConfig.textProperties.font = .systemFont(ofSize: adjustViewForNarrowDisplay ? 16 : 18, weight: .bold)
            contentConfig.textProperties.adjustsFontSizeToFitWidth = true
            contentConfig.secondaryText = NSLocalizedString("Fix now by turning Notifications, Critical Alerts and Time Sensitive Notifications ON.", comment: "Secondary text for alerts disabled warning, which appears on the main status screen.")
            contentConfig.secondaryTextProperties.color = .white
            contentConfig.secondaryTextProperties.font = .systemFont(ofSize: adjustViewForNarrowDisplay ? 13 : 15)
            contentConfiguration = contentConfig

            var backgroundConfig = backgroundConfiguration?.updated(for: state)
            backgroundConfig?.backgroundColor = .critical
            backgroundConfiguration = backgroundConfig
            backgroundConfiguration?.backgroundInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 5, trailing: 10)
            backgroundConfiguration?.cornerRadius = 10
            if fullBleedTopInset != nil {
                applyFullBleedBackground()
            }

            let disclosureIndicator = UIImage(systemName: "chevron.right")?.withTintColor(.white)
            let imageView = UIImageView(image: disclosureIndicator)
            imageView.tintColor = .white
            accessoryView = imageView

            contentView.directionalLayoutMargins = NSDirectionalEdgeInsets(top: (fullBleedTopInset ?? 0) + 6, leading: 0, bottom: 13, trailing: 0)
        }
    }

    private class MuteAlertsWarningCell: UITableViewCell {
        var formattedAlertMuteEndTime: String = NSLocalizedString("Unknown", comment: "label for when the alert mute end time is unknown")
        var fullBleedTopInset: CGFloat?

        fileprivate class GradientView: UIView {
            override static var layerClass: AnyClass { CAGradientLayer.self }
        }
        
        override func updateConfiguration(using state: UICellConfigurationState) {
            super.updateConfiguration(using: state)

            let adjustViewForNarrowDisplay = bounds.width < 350

            var contentConfig = defaultContentConfiguration().updated(for: state)
            let title = NSMutableAttributedString(string: NSLocalizedString("All Alerts Muted", comment: "Warning text for when alerts are muted"))
            let image = UIImage(systemName: "speaker.slash.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 25, weight: .thin, scale: .large))
            contentConfig.image = image
            contentConfig.imageProperties.tintColor = .white
            contentConfig.attributedText = title
            contentConfig.textProperties.color = .white
            contentConfig.textProperties.font = .systemFont(ofSize: adjustViewForNarrowDisplay ? 16 : 18, weight: .semibold)
            contentConfig.textProperties.adjustsFontSizeToFitWidth = true
            contentConfig.secondaryText = String(format: NSLocalizedString("Until %1$@", comment: "indication of when alerts will be unmuted (1: time when alerts unmute)"), formattedAlertMuteEndTime)
            contentConfig.secondaryTextProperties.color = .white
            contentConfig.secondaryTextProperties.font = .systemFont(ofSize: adjustViewForNarrowDisplay ? 13 : 15)
            contentConfiguration = contentConfig

            let backgroundGradient = GradientView()
            (backgroundGradient.layer as? CAGradientLayer)?.colors = [UIColor.warning.cgColor, UIColor.warning.withAlphaComponent(0.9).cgColor]
            
            var backgroundConfig = backgroundConfiguration?.updated(for: state)
            backgroundConfig?.customView = backgroundGradient
            backgroundConfiguration = backgroundConfig
            backgroundConfiguration?.backgroundInsets = NSDirectionalEdgeInsets(top: 0, leading: 5, bottom: 5, trailing: 5)
            backgroundConfiguration?.cornerRadius = 10
            if fullBleedTopInset != nil {
                applyFullBleedBackground()
            }

            let unmuteIndicator = UIImage(systemName: "stop.circle")?.withTintColor(.white)
            let imageView = UIImageView(image: unmuteIndicator)
            imageView.tintColor = .white
            imageView.frame.size = CGSize(width: 30, height: 30)
            accessoryView = imageView

            contentView.directionalLayoutMargins = NSDirectionalEdgeInsets(top: (fullBleedTopInset ?? 0) + 6, leading: 0, bottom: 13, trailing: 0)
        }
    }
    
    /// Says what became of the last manual bolus. A pod that is out of range fails several
    /// seconds after the bolus screen has closed, and a meal's carbs are already saved by then,
    /// so this has to be unambiguous about which half went in.
    private class BolusRecoveryBannerCell: UITableViewCell {
        var attempt: ManualBolusRecovery.Attempt?

        private static let unitsFormatter: NumberFormatter = {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 2
            return formatter
        }()

        private static let carbsFormatter: NumberFormatter = {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 0
            return formatter
        }()

        struct Content {
            let title: String
            let detail: String
            let symbolName: String
            let background: UIColor
            // The yellow of .warning is light in both light and dark mode, so white text on it
            // is unreadable. Each state carries its own foreground rather than assuming white.
            let foreground: UIColor
        }

        static func content(for attempt: ManualBolusRecovery.Attempt) -> Content {
            let units = unitsFormatter.string(from: NSNumber(value: attempt.units)) ?? ""
            let carbsSentence: String? = attempt.carbGrams
                .flatMap { carbsFormatter.string(from: NSNumber(value: $0)) }
                .map { String(format: NSLocalizedString("%1$@ g of carbs are already saved — do not enter the meal again.", comment: "Banner detail warning against re-entering a meal whose carbs were saved (1: carb amount)"), $0) }

            let title: String
            let detail: String
            let symbolName: String
            let background: UIColor
            let foreground: UIColor

            switch attempt.outcome {
            case .delivering:
                title = NSLocalizedString("Delivering Bolus", comment: "Banner title while a manual bolus is being sent to the pump")
                detail = String(format: NSLocalizedString("%1$@ U — keep your phone near the pod.", comment: "Banner detail while a manual bolus is being sent (1: bolus amount)"), units)
                symbolName = "arrow.triangle.2.circlepath"
                background = .insulinTintColor
                foreground = .white

            case .notDelivered(let reason):
                title = NSLocalizedString("Insulin Was Not Delivered", comment: "Banner title when a manual bolus definitely failed")
                var sentences = [String(format: NSLocalizedString("%1$@ U did not reach the pod.", comment: "Banner detail naming the bolus that failed (1: bolus amount)"), units)]
                if let carbsSentence {
                    sentences.append(carbsSentence)
                }
                if let reason, !reason.isEmpty {
                    sentences.append(reason)
                }
                sentences.append(NSLocalizedString("Tap to deliver the insulin again.", comment: "Banner detail inviting a retry of a failed bolus"))
                detail = sentences.joined(separator: " ")
                symbolName = "exclamationmark.triangle.fill"
                background = .critical
                foreground = .white

            case .uncertain:
                title = NSLocalizedString("Delivery Is Uncertain", comment: "Banner title when Loop cannot tell whether a bolus was delivered")
                var sentences = [String(format: NSLocalizedString("Loop cannot tell whether %1$@ U was delivered. Do not bolus again.", comment: "Banner detail for an uncertain bolus (1: bolus amount)"), units)]
                if let carbsSentence {
                    sentences.append(carbsSentence)
                }
                sentences.append(NSLocalizedString("Keep your phone near the pod until Loop reconnects.", comment: "Banner detail asking the user to stay near the pod"))
                detail = sentences.joined(separator: " ")
                symbolName = "questionmark.circle.fill"
                background = .warning
                foreground = .black
            }

            return Content(title: title, detail: detail, symbolName: symbolName, background: background, foreground: foreground)
        }

        /// The banner sits at the bottom of the table, where anything the glucose chart
        /// over-claims gets clipped by the toolbar — so its height is measured, not assumed.
        static func estimatedHeight(for attempt: ManualBolusRecovery.Attempt, width: CGFloat) -> CGFloat {
            let content = content(for: attempt)
            let narrow = width < 350
            let titleFont = UIFont.systemFont(ofSize: narrow ? 16 : 18, weight: .bold)
            let detailFont = UIFont.systemFont(ofSize: narrow ? 13 : 15)

            // Background insets, the leading symbol, the trailing accessory and the gaps between.
            let textWidth = max(80, width - 20 - 34 - 12 - 30 - 24)
            let bounding = CGSize(width: textWidth, height: .greatestFiniteMagnitude)

            func height(of text: String, font: UIFont) -> CGFloat {
                ceil((text as NSString).boundingRect(
                    with: bounding,
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: [.font: font],
                    context: nil
                ).height)
            }

            // 6 top margin + 13 bottom margin + 5 bottom background inset + 2 line gap.
            return height(of: content.title, font: titleFont) + height(of: content.detail, font: detailFont) + 26
        }

        override func updateConfiguration(using state: UICellConfigurationState) {
            super.updateConfiguration(using: state)

            guard let attempt else { return }

            let adjustViewForNarrowDisplay = bounds.width < 350
            let content = Self.content(for: attempt)
            let foreground = content.foreground

            var contentConfig = defaultContentConfiguration().updated(for: state)
            contentConfig.image = UIImage(systemName: content.symbolName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold, scale: .medium))
            contentConfig.imageProperties.tintColor = foreground
            contentConfig.text = content.title
            contentConfig.textProperties.color = foreground
            contentConfig.textProperties.font = .systemFont(ofSize: adjustViewForNarrowDisplay ? 16 : 18, weight: .bold)
            contentConfig.textProperties.adjustsFontSizeToFitWidth = true
            contentConfig.secondaryText = content.detail
            contentConfig.secondaryTextProperties.color = foreground
            contentConfig.secondaryTextProperties.font = .systemFont(ofSize: adjustViewForNarrowDisplay ? 13 : 15)
            contentConfig.secondaryTextProperties.numberOfLines = 0
            contentConfiguration = contentConfig

            var backgroundConfig = backgroundConfiguration?.updated(for: state)
            backgroundConfig?.backgroundColor = content.background
            backgroundConfiguration = backgroundConfig
            backgroundConfiguration?.backgroundInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 5, trailing: 10)
            backgroundConfiguration?.cornerRadius = 10

            if attempt.isRetryable {
                let imageView = UIImageView(image: UIImage(systemName: "arrow.clockwise"))
                imageView.tintColor = foreground
                accessoryView = imageView
            } else {
                accessoryView = nil
            }

            contentView.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 13, trailing: 0)
        }
    }

    /// The low watch: an open suggestion of fast carbs with its buttons.
    private class LowWatchCell: UITableViewCell {
        func configure(action: LowWatchAction, onEnter: @escaping (LowWatchAction) -> Void, onDecline: @escaping (LowWatchAction) -> Void) {
            selectionStyle = .none
            backgroundColor = .clear
            if #available(iOS 16.0, *) {
                contentConfiguration = UIHostingConfiguration {
                    LowWatchCard(action: action, onEnter: onEnter, onDecline: onDecline)
                        .padding(.vertical, 12)
                        .padding(.horizontal)
                        .background(CardBackground())
                }
                .margins(.horizontal, HomeLayout.horizontalMargin)
                .margins(.vertical, HomeLayout.verticalMargin)
            } else {
                var content = defaultContentConfiguration()
                content.text = LowWatchText.title(action) + " " + LowWatchText.reason(action)
                contentConfiguration = content
            }
        }
    }

    /// An expired pod that still delivers, with the button that stops its beeping.
    private class PodExpiryCell: UITableViewCell {
        func configure(banner: PodExpiryBanner, onStop: @escaping () -> Void) {
            selectionStyle = .none
            backgroundColor = .clear
            contentConfiguration = UIHostingConfiguration {
                PodExpiryCard(banner: banner, onStop: onStop)
                    .padding(.vertical, 12)
                    .padding(.horizontal)
                    .background(CardBackground())
            }
            .margins(.horizontal, HomeLayout.horizontalMargin)
            .margins(.vertical, HomeLayout.verticalMargin)
        }
    }

    /// The high watch: its suggestion with Review and Decline, or the dose it just gave.
    private class HighWatchCell: UITableViewCell {
        func configure(card: EveningWatchCardContent, onReview: @escaping (EveningWatchAction) -> Void, onDecline: @escaping (EveningWatchAction) -> Void) {
            selectionStyle = .none
            backgroundColor = .clear
            contentConfiguration = UIHostingConfiguration {
                EveningWatchCard(card: card, onReview: onReview, onDecline: onDecline)
                    .padding(.vertical, 12)
                    .padding(.horizontal)
                    .background(CardBackground())
            }
            .margins(.horizontal, HomeLayout.horizontalMargin)
            .margins(.vertical, HomeLayout.verticalMargin)
        }
    }

    /// The carb screen with the low watch's grams, eaten now, to change or save.
    private func enterLowWatchCarbs(_ actionID: String) {
        guard let action = LowWatchManager.shared.action(withID: actionID), action.state == .open else { return }
        if presentedViewController != nil {
            dismiss(animated: false)
        }
        presentCarbEntryScreen(.forLowWatch(action))
    }

    /// The bolus screen with the evening watch's dose in the field, to change or deliver.
    private func reviewEveningWatchSuggestion(_ actionID: String) {
        guard let action = EveningWatchManager.shared.action(withID: actionID), action.state == .open else { return }
        if presentedViewController != nil {
            dismiss(animated: false)
        }
        presentBolusEntryView(bolusSuggestion: BolusSuggestion(
            id: action.id,
            units: action.units,
            reason: EveningWatchText.symbol + " " + EveningWatchText.reason(action)
        ))
    }

    /// Retries only the insulin. The carbs were saved before the bolus was requested, so this
    /// never routes back to the meal screen — that route is what doubled people's carb entries.
    private func bolusRecoveryBannerTapped() {
        guard let attempt = bolusRecoveryAttempt else { return }

        switch attempt.outcome {
        case .delivering:
            break

        case .uncertain:
            let alert = UIAlertController(
                title: NSLocalizedString("Delivery Is Uncertain", comment: "Banner title when Loop cannot tell whether a bolus was delivered"),
                message: NSLocalizedString("Loop lost contact with the pod before it could confirm this bolus, so it may or may not have been delivered. Delivering it again could give a double dose. Keep your phone near the pod — Loop reads the pod's own record as soon as it reconnects, and insulin delivery will show what happened.", comment: "Explanation shown when a bolus outcome is uncertain"),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: "The title of the OK action"), style: .default) { _ in
                self.deviceManager.manualBolusRecovery.dismiss()
            })
            present(alert, animated: true)

        case .notDelivered:
            let units = NumberFormatter.localizedString(from: NSNumber(value: attempt.units), number: .decimal)
            let alert = UIAlertController(
                title: String(format: NSLocalizedString("Deliver %1$@ U again?", comment: "Confirmation title for retrying a failed bolus (1: bolus amount)"), units),
                message: NSLocalizedString("This delivers only the insulin. Any carbs from this meal are already saved and will not be entered a second time.", comment: "Confirmation message for retrying a failed bolus"),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: NSLocalizedString("Not Now", comment: "Button dismissing the failed bolus banner without retrying"), style: .cancel) { _ in
                self.deviceManager.manualBolusRecovery.dismiss()
            })
            alert.addAction(UIAlertAction(title: NSLocalizedString("Deliver", comment: "Button text to deliver a bolus"), style: .default) { _ in
                self.deviceManager.retryManualBolus()
            })
            present(alert, animated: true)
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch Section(rawValue: indexPath.section)! {
        case .bolusRecovery:
            let cell = tableView.dequeueReusableCell(withIdentifier: BolusRecoveryBannerCell.className, for: indexPath) as! BolusRecoveryBannerCell
            cell.attempt = bolusRecoveryAttempt
            cell.setNeedsUpdateConfiguration()
            return cell
        case .lowWatch:
            let cell = tableView.dequeueReusableCell(withIdentifier: LowWatchCell.className, for: indexPath) as! LowWatchCell
            if let action = lowWatchSuggestion {
                cell.configure(
                    action: action,
                    onEnter: { [weak self] action in self?.enterLowWatchCarbs(action.id) },
                    onDecline: { action in LowWatchManager.shared.decline(action.id) }
                )
            }
            return cell
        case .podExpiry:
            let cell = tableView.dequeueReusableCell(withIdentifier: PodExpiryCell.className, for: indexPath) as! PodExpiryCell
            if let banner = podExpiryBanner {
                cell.configure(banner: banner) {
                    Task { await PodExpiryManager.shared.stopBeeping() }
                }
            }
            return cell
        case .highWatch:
            let cell = tableView.dequeueReusableCell(withIdentifier: HighWatchCell.className, for: indexPath) as! HighWatchCell
            if let card = highWatchBanner {
                cell.configure(
                    card: card,
                    onReview: { [weak self] action in self?.reviewEveningWatchSuggestion(action.id) },
                    onDecline: { action in EveningWatchManager.shared.decline(action.id) }
                )
            }
            return cell
        case .alertWarning:
            let fullBleedTopInset: CGFloat? = cornerClearanceTopInset > 0 ? cornerClearanceTopInset : nil
            if alertPermissionsChecker.showWarning {
                let cell = tableView.dequeueReusableCell(withIdentifier: AlertPermissionsDisabledWarningCell.className, for: indexPath) as! AlertPermissionsDisabledWarningCell
                cell.fullBleedTopInset = fullBleedTopInset
                return cell
            } else {
                let cell = tableView.dequeueReusableCell(withIdentifier: MuteAlertsWarningCell.className, for: indexPath) as! MuteAlertsWarningCell
                cell.formattedAlertMuteEndTime = alertMuter.formattedEndTime
                cell.fullBleedTopInset = fullBleedTopInset
                cell.selectionStyle = .none
                return cell
            }
        case .hud:
            // LoopFollow's Home: the loop and glucose card, the sensor and pod tiles and the
            // four numbers, in place of the HUD.
            let cell = tableView.dequeueReusableCell(withIdentifier: HomeHeaderTableViewCell.className, for: indexPath) as! HomeHeaderTableViewCell
            cell.configure(model: homeStatusModel)
            return cell
        case .charts:
            let chartRow = visibleChartRows[indexPath.row]

            if #available(iOS 17.0, *), interactiveChartAvailable {
                switch chartRow {
                case .glucose:
                    let cell = tableView.dequeueReusableCell(withIdentifier: HomeChartCardTableViewCell.className, for: indexPath) as! HomeChartCardTableViewCell
                    cell.configure(
                        model: bgChartModel,
                        showsSmallGraph: BGChartSettings.shared.showSmallGraph,
                        smallGraphHeight: Self.smallChartRowHeight,
                        onEditCarbEntry: { [weak self] id in
                            self?.presentCarbEntryEditor(carbEntryID: id)
                        }
                    )
                    return cell
                case .glucoseOverview:
                    let cell = tableView.dequeueReusableCell(withIdentifier: Self.bgChartCellIdentifier, for: indexPath) as! BGChartTableViewCell
                    cell.configure(model: bgChartModel, config: .small)
                    return cell
                case .stats:
                    let cell = tableView.dequeueReusableCell(withIdentifier: HomeStatsTableViewCell.className, for: indexPath) as! HomeStatsTableViewCell
                    cell.configure(model: timeInRangeModel) { [weak self] in
                        self?.presentFullStatistics()
                    }
                    return cell
                case .detailsHeader:
                    let cell = tableView.dequeueReusableCell(withIdentifier: ChartDetailsHeaderCell.className, for: indexPath) as! ChartDetailsHeaderCell
                    cell.isExpanded = chartDetailsExpanded
                    cell.setNeedsUpdateConfiguration()
                    return cell
                case .prediction:
                    let cell = tableView.dequeueReusableCell(withIdentifier: ChartDetailsNavigationCell.className, for: indexPath) as! ChartDetailsNavigationCell
                    cell.title = NSLocalizedString("Predicted Glucose", comment: "Title of the row that opens the predicted glucose breakdown")
                    cell.setNeedsUpdateConfiguration()
                    return cell
                case .iob, .dose, .cob:
                    break
                }
            }

            let cell = tableView.dequeueReusableCell(withIdentifier: ChartTableViewCell.className, for: indexPath) as! ChartTableViewCell

            switch chartRow {
            case .glucose:
                cell.setChartGenerator(generator: { [weak self] (frame) in
                    return self?.statusCharts.glucoseChart(withFrame: frame)?.view
                })
                cell.setTitleLabelText(label: NSLocalizedString("Glucose", comment: "The title of the glucose and prediction graph"))
                cell.doesNavigate = automaticDosingStatus.automaticDosingEnabled || !FeatureFlags.simpleBolusCalculatorEnabled
            case .glucoseOverview, .stats, .detailsHeader, .prediction:
                // Only reachable on iOS 17+, where the branch above returned.
                break
            case .iob:
                cell.setChartGenerator(generator: { [weak self] (frame) in
                    return self?.statusCharts.iobChart(withFrame: frame)?.view
                })
                cell.setTitleLabelText(label: NSLocalizedString("Active Insulin", comment: "The title of the Insulin On-Board graph"))
            case .dose:
                cell.setChartGenerator(generator: { [weak self] (frame) in
                    return self?.statusCharts.doseChart(withFrame: frame)?.view
                })
                cell.setTitleLabelText(label: NSLocalizedString("Insulin Delivery", comment: "The title of the insulin delivery graph"))
            case .cob:
                cell.setChartGenerator(generator: { [weak self] (frame) in
                    return self?.statusCharts.cobChart(withFrame: frame)?.view
                })
                cell.setTitleLabelText(label: NSLocalizedString("Active Carbohydrates", comment: "The title of the Carbs On-Board graph"))
            }

            self.tableView(tableView, updateSubtitleFor: cell, at: indexPath)

            let alpha: CGFloat = charts.gestureRecognizer?.state == .possible ? 1 : 0
            cell.setAlpha(alpha: alpha)

            cell.setSubtitleTextColor(color: UIColor.secondaryLabel)
            cell.applyHomeCardBackground()

            return cell
        case .status:

            func getTitleSubtitleCell() -> TitleSubtitleTableViewCell {
                let cell = tableView.dequeueReusableCell(withIdentifier: TitleSubtitleTableViewCell.className, for: indexPath) as! TitleSubtitleTableViewCell
                cell.selectionStyle = .none
                cell.applyHomeCardBackground()
                cell.titleLabel.text = nil
                cell.subtitleLabel.text = nil
                cell.accessoryView = nil
                return cell
            }

            switch StatusRow(rawValue: indexPath.row)! {
            case .status:
                switch statusRowMode {
                case .hidden:
                    let cell = getTitleSubtitleCell()
                    return cell
                case .scheduleOverrideEnabled(let override):
                    let cell = getTitleSubtitleCell()
                    switch override.context {
                    case .preMeal:
                        let symbolAttachment = NSTextAttachment()
                        symbolAttachment.image = UIImage(named: "Pre-Meal-symbol")?.withTintColor(.carbTintColor)

                        let attributedString = NSMutableAttributedString(attachment: symbolAttachment)
                        attributedString.append(NSAttributedString(string: NSLocalizedString(" Pre-meal Preset", comment: "Status row title for premeal override enabled (leading space is to separate from symbol)")))
                        cell.titleLabel.attributedText = attributedString
                    case .legacyWorkout:
                        let symbolAttachment = NSTextAttachment()
                        symbolAttachment.image = UIImage(named: "workout-symbol")?.withTintColor(.glucoseTintColor)

                        let attributedString = NSMutableAttributedString(attachment: symbolAttachment)
                        attributedString.append(NSAttributedString(string: NSLocalizedString(" Workout Preset", comment: "Status row title for workout override enabled (leading space is to separate from symbol)")))
                        cell.titleLabel.attributedText = attributedString
                    case .preset(let preset):
                        cell.titleLabel.text = String(format: NSLocalizedString("%@ %@", comment: "The format for an active custom preset. (1: preset symbol)(2: preset name)"), preset.symbol, preset.name)
                    case .custom:
                        cell.titleLabel.text = NSLocalizedString("Custom Preset", comment: "The title of the cell indicating a generic custom preset is enabled")
                    }

                    if override.isActive() {
                        switch override.duration {
                        case .finite:
                            let endTimeText = DateFormatter.localizedString(from: override.activeInterval.end, dateStyle: .none, timeStyle: .short)
                            cell.subtitleLabel.text = String(format: NSLocalizedString("until %@", comment: "The format for the description of a custom preset end date"), endTimeText)
                        case .indefinite:
                            cell.subtitleLabel.text = InsulinNeed.isInsulinNeed(override) ? InsulinNeed.current(override)?.when() : nil
                        }
                    } else if InsulinNeed.isInsulinNeed(override) {
                        cell.subtitleLabel.text = InsulinNeed.current(override)?.when()
                    } else {
                        let startTimeText = DateFormatter.localizedString(from: override.startDate, dateStyle: .none, timeStyle: .short)
                        cell.subtitleLabel.text = String(format: NSLocalizedString("starting at %@", comment: "The format for the description of a custom preset start date"), startTimeText)
                    }

                    return cell
                case .enactingBolus:
                    let cell = getTitleSubtitleCell()
                    cell.titleLabel.text = NSLocalizedString("Starting Bolus", comment: "The title of the cell indicating a bolus is being sent")

                    let indicatorView = UIActivityIndicatorView(style: .default)
                    indicatorView.startAnimating()
                    cell.accessoryView = indicatorView
                    return cell
                case .bolusing(let dose):
                    let progressCell = tableView.dequeueReusableCell(withIdentifier: BolusProgressTableViewCell.className, for: indexPath) as! BolusProgressTableViewCell
                    progressCell.selectionStyle = .none
                    progressCell.totalUnits = dose.programmedUnits
                    progressCell.tintColor = .insulinTintColor
                    progressCell.deliveredUnits = bolusProgressReporter?.progress.deliveredUnits
                    progressCell.applyHomeCardBackground()
                    return progressCell
                case .cancelingBolus:
                    let cell = getTitleSubtitleCell()
                    cell.titleLabel.text = NSLocalizedString("Canceling Bolus", comment: "The title of the cell indicating a bolus is being canceled")

                    let indicatorView = UIActivityIndicatorView(style: .default)
                    indicatorView.startAnimating()
                    cell.accessoryView = indicatorView
                    return cell
                case .pumpSuspended(let resuming):
                    let cell = getTitleSubtitleCell()
                    cell.titleLabel.text = NSLocalizedString("Insulin Suspended", comment: "The title of the cell indicating the pump is suspended")

                    if resuming {
                        let indicatorView = UIActivityIndicatorView(style: .default)
                        indicatorView.startAnimating()
                        cell.accessoryView = indicatorView
                    } else {
                        cell.subtitleLabel.text = NSLocalizedString("Tap to Resume", comment: "The subtitle of the cell displaying an action to resume insulin delivery")
                    }
                    cell.selectionStyle = .default
                    return cell
                case .onboardingSuspended:
                    let cell = tableView.dequeueReusableCell(withIdentifier: IconTitleSubtitleTableViewCell.className, for: indexPath) as! IconTitleSubtitleTableViewCell
                    cell.selectionStyle = .default
                    cell.applyHomeCardBackground()
                    cell.iconImageView.image = UIImage(systemName: "exclamationmark.circle.fill")
                    cell.iconImageView.tintColor = .warning
                    cell.iconImageView.contentMode = .scaleAspectFit
                    cell.iconImageView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 28)
                    cell.titleLabel.text = NSLocalizedString("Setup Incomplete", comment: "The title of the cell indicating that onboarding is suspended")
                    cell.subtitleLabel.text = NSLocalizedString("Tap to Resume", comment: "The subtitle of the cell displaying an action to resume onboarding")
                    cell.accessoryView = nil
                    return cell
                case .recommendManualGlucoseEntry:
                    let cell = getTitleSubtitleCell()
                    cell.titleLabel.text = NSLocalizedString("No Recent Glucose", comment: "The title of the cell indicating that there is no recent glucose")
                    cell.subtitleLabel.text = NSLocalizedString("Tap to Add", comment: "The subtitle of the cell displaying an action to add a manually measurement glucose value")
                    cell.selectionStyle = .default
                    let imageView = UIImageView(image: UIImage(named: "drop.circle"))
                    imageView.tintColor = .glucoseTintColor
                    cell.accessoryView = imageView
                    return cell
                }
            }
        }
    }

    private func tableView(_ tableView: UITableView, updateSubtitleFor cell: ChartTableViewCell, at indexPath: IndexPath) {
        switch Section(rawValue: indexPath.section)! {
        case .charts:
            switch visibleChartRows[indexPath.row] {
            case .glucoseOverview, .stats, .detailsHeader, .prediction:
                break
            case .glucose:
                if let eventualGlucose = eventualGlucoseDescription {
                    cell.setSubtitleLabel(label: String(format: NSLocalizedString("Eventually %@", comment: "The subtitle format describing eventual glucose. (1: localized glucose value description)"), eventualGlucose))
                } else {
                    cell.setSubtitleLabel(label: nil)
                }
                cell.doesNavigate = automaticDosingStatus.automaticDosingEnabled || !FeatureFlags.simpleBolusCalculatorEnabled
            case .iob:
                if let currentIOB = currentIOBDescription {
                    cell.setSubtitleLabel(label: currentIOB)
                } else {
                    cell.setSubtitleLabel(label: nil)
                }
            case .dose:
                let integerFormatter = NumberFormatter()
                integerFormatter.maximumFractionDigits = 0

                if  let total = totalDelivery,
                    let totalString = integerFormatter.string(from: total) {
                    cell.setSubtitleLabel(label: String(format: NSLocalizedString("%@ U Total", comment: "The subtitle format describing total insulin. (1: localized insulin total)"), totalString))
                } else {
                    cell.setSubtitleLabel(label: nil)
                }
            case .cob:
                if let currentCOB = currentCOBDescription {
                    cell.setSubtitleLabel(label: currentCOB)
                } else {
                    cell.setSubtitleLabel(label: nil)
                }
            }
        case .hud, .status, .alertWarning, .bolusRecovery, .lowWatch, .highWatch, .podExpiry:
            break
        }
    }

    // MARK: - UITableViewDelegate

    override func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        switch Section(rawValue: indexPath.section)! {
        case .charts:
            // The cards at the top, measured at the table's width.
            let hudHeight = shouldShowHUD ? homeHeaderHeight : 0
            var availableSize = landscapeMode ? max(tableView.bounds.width, tableView.bounds.height) : tableView.bounds.height
            availableSize -= (tableView.safeAreaInsets.top + tableView.safeAreaInsets.bottom + tableView.contentInset.top + hudHeight)

            let chartRow = visibleChartRows[indexPath.row]

            guard interactiveChartAvailable else {
                switch chartRow {
                case .glucose:
                    return max(106, 0.37 * availableSize)
                default:
                    return max(106, 0.21 * availableSize)
                }
            }

            switch chartRow {
            case .glucose:
                // The main chart takes whatever the rows down to the statistics leave, so they
                // all fit above the toolbar. "Insulin & Carbohydrates" starts under it.
                var remaining = availableSize
                if shouldShowStatus {
                    remaining -= Self.statusRowEstimatedHeight
                }
                if shouldShowBannerWarning {
                    remaining -= Self.bannerRowEstimatedHeight
                }
                if let attempt = bolusRecoveryAttempt {
                    // The banner sits under "Insulin & Carbohydrates", so both have to fit.
                    remaining -= BolusRecoveryBannerCell.estimatedHeight(for: attempt, width: tableView.bounds.width)
                    remaining -= fixedChartRowHeight(.detailsHeader)
                }
                if lowWatchSuggestion != nil {
                    remaining -= UIFontMetrics(forTextStyle: .body).scaledValue(for: Self.lowWatchRowEstimatedHeight)
                }
                if let banner = podExpiryBanner {
                    remaining -= UIFontMetrics(forTextStyle: .body).scaledValue(for: banner.showsButton ? Self.podExpiryRowEstimatedHeight : Self.podExpiryRowEstimatedHeight - 46)
                }
                if let banner = highWatchBanner {
                    remaining -= UIFontMetrics(forTextStyle: .body).scaledValue(for: banner.isSuggestion ? Self.lowWatchRowEstimatedHeight : 46 + 18 * CGFloat(max(1, banner.tonight.count)))
                }
                for row in visibleChartRows.prefix(while: { $0 != .detailsHeader }) where row != .glucose {
                    remaining -= fixedChartRowHeight(row)
                }
                // The card also holds its title with the span control and the small chart.
                let cardExtra = UIFontMetrics(forTextStyle: .subheadline).scaledValue(for: Self.chartCardHeaderHeight)
                    + (BGChartSettings.shared.showSmallGraph ? Self.smallChartRowHeight : 0)
                    + 2 * HomeLayout.verticalMargin
                // The plot keeps at least `minimumMainChartInCardHeight`; past that, the screen scrolls.
                return max(Self.minimumMainChartInCardHeight + cardExtra, remaining)
            case .glucoseOverview, .stats, .detailsHeader, .prediction:
                return fixedChartRowHeight(chartRow)
            case .iob, .dose, .cob:
                return max(106, 0.21 * availableSize)
            }
        case .hud, .status, .alertWarning, .bolusRecovery, .lowWatch, .highWatch, .podExpiry:
            return UITableView.automaticDimension
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        switch Section(rawValue: indexPath.section)! {
        case .bolusRecovery:
            tableView.deselectRow(at: indexPath, animated: true)
            bolusRecoveryBannerTapped()
        case .lowWatch, .highWatch, .podExpiry:
            tableView.deselectRow(at: indexPath, animated: true)
        case .alertWarning:
            if alertPermissionsChecker.showWarning {
                tableView.deselectRow(at: indexPath, animated: true)
                AlertPermissionsChecker.gotoSettings()
            } else {
                tableView.deselectRow(at: indexPath, animated: true)
                presentUnmuteAlertConfirmation()
            }
        case .hud:
            break
        case .status:
            switch StatusRow(rawValue: indexPath.row)! {
            case .status:
                tableView.deselectRow(at: indexPath, animated: true)

                switch statusRowMode {
                case .pumpSuspended(let resuming) where !resuming:
                    updateBannerAndHUDandStatusRows(statusRowMode: .pumpSuspended(resuming: true) , newSize: nil, animated: true)
                    deviceManager.pumpManager?.resumeDelivery() { (error) in
                        DispatchQueue.main.async {
                            if let error = error {
                                let alert = UIAlertController(with: error, title: NSLocalizedString("Failed to Resume Insulin Delivery", comment: "The alert title for a resume error"))
                                self.present(alert, animated: true, completion: nil)
                                if case .suspended = self.basalDeliveryState {
                                    self.updateBannerAndHUDandStatusRows(statusRowMode: .pumpSuspended(resuming: false), newSize: nil, animated: true)
                                }
                            } else {
                                self.updateBannerAndHUDandStatusRows(statusRowMode: self.determineStatusRowMode(), newSize: nil, animated: true)
                                self.refreshContext.update(with: .insulin)
                                self.log.debug("[reloadData] after manually resuming suspend")
                                self.reloadData()
                            }
                        }
                    }
                case .scheduleOverrideEnabled(let override):
                    switch override.context {
                    case .preMeal, .legacyWorkout:
                        break
                    case .preset where InsulinNeed.isInsulinNeed(override):
                        presentInsulinNeed()
                    default:
                        let vc = AddEditOverrideTableViewController(glucoseUnit: statusCharts.glucose.glucoseUnit)
                        vc.inputMode = .editOverride(override)
                        vc.delegate = self
                        show(vc, sender: tableView.cellForRow(at: indexPath))
                    }
                case .bolusing:
                    updateBannerAndHUDandStatusRows(statusRowMode: .cancelingBolus, newSize: nil, animated: true)
                    deviceManager.pumpManager?.cancelBolus() { (result) in
                        DispatchQueue.main.async {
                            switch result {
                            case .success:
                                // show user confirmation and actual delivery amount?
                                break
                            case .failure(let error):
                                self.presentErrorCancelingBolus(error)
                                if case .inProgress(let dose) = self.bolusState {
                                    self.updateBannerAndHUDandStatusRows(statusRowMode: .bolusing(dose: dose), newSize: nil, animated: true)
                                } else {
                                    self.updateBannerAndHUDandStatusRows(statusRowMode: .hidden, newSize: nil, animated: true)
                                }
                            }
                        }
                    }
                case .onboardingSuspended:
                    onboardingManager.resume()
                case .recommendManualGlucoseEntry:
                    presentBolusEntryView(enableManualGlucoseEntry: true)
                default:
                    break
                }
            }
        case .charts:
            switch visibleChartRows[indexPath.row] {
            case .glucose:
                if interactiveChartAvailable {
                    // The interactive chart owns its own gestures; a tap on it
                    // selects a mark rather than navigating away.
                    break
                }
                if automaticDosingStatus.automaticDosingEnabled || !FeatureFlags.simpleBolusCalculatorEnabled {
                    performSegue(withIdentifier: PredictionTableViewController.className, sender: indexPath)
                }
            case .glucoseOverview, .stats:
                break
            case .detailsHeader:
                tableView.deselectRow(at: indexPath, animated: true)
                toggleChartDetails()
            case .prediction:
                tableView.deselectRow(at: indexPath, animated: true)
                performSegue(withIdentifier: PredictionTableViewController.className, sender: indexPath)
            case .iob, .dose:
                performSegue(withIdentifier: InsulinDeliveryTableViewController.className, sender: indexPath)
            case .cob:
                performSegue(withIdentifier: CarbAbsorptionViewController.className, sender: indexPath)
            }
        }
    }

    private func presentUnmuteAlertConfirmation() {
        let title = NSLocalizedString("Unmute Alerts?", comment: "The alert title for unmute alert confirmation")
        let body = NSLocalizedString("Tap Unmute to resume sound for your alerts and alarms.", comment: "The alert body for unmute alert confirmation")
        let action = UIAlertAction(
            title: NSLocalizedString("Unmute", comment: "The title of the action used to unmute alerts"),
            style: .default) { _ in
                self.alertMuter.unmuteAlerts()
            }
        let alert = UIAlertController(title: title, message: body, preferredStyle: .alert)
        alert.addAction(action)
        alert.addCancelAction { _ in }
        present(alert, animated: true, completion: nil)
    }

    private func presentErrorCancelingBolus(_ error: (Error)) {
        log.error("Error Canceling Bolus: %@", error.localizedDescription)
        let title = NSLocalizedString("Error Canceling Bolus", comment: "The alert title for an error while canceling a bolus")
        let body = NSLocalizedString("Unable to stop the bolus in progress. Move your iPhone closer to the pump and try again. Check your insulin delivery history for details, and monitor your glucose closely.", comment: "The alert body for an error while canceling a bolus")
        let action = UIAlertAction(
            title: NSLocalizedString("com.loudnate.LoopKit.errorAlertActionTitle", value: "OK", comment: "The title of the action used to dismiss an error alert"), style: .default)
        let alert = UIAlertController(title: title, message: body, preferredStyle: .alert)
        alert.addAction(action)
        present(alert, animated: true, completion: nil)
    }

    // MARK: - Actions

    override func restoreUserActivityState(_ activity: NSUserActivity) {
        switch activity.activityType {
        case NSUserActivity.newCarbEntryActivityType:
            presentCarbEntryScreen(activity)
        default:
            break
        }
    }

    override func prepare(for segue: UIStoryboardSegue, sender: Any?) {
        super.prepare(for: segue, sender: sender)

        var targetViewController = segue.destination

        if let navVC = targetViewController as? UINavigationController, let topViewController = navVC.topViewController {
            targetViewController = topViewController
        }

        switch targetViewController {
        case let vc as CarbAbsorptionViewController:
            vc.isOnboardingComplete = onboardingManager.isComplete
            vc.automaticDosingStatus = automaticDosingStatus
            vc.deviceManager = deviceManager
            vc.hidesBottomBarWhenPushed = true
        case let vc as InsulinDeliveryTableViewController:
            vc.deviceManager = deviceManager
            vc.hidesBottomBarWhenPushed = true
            vc.enableEntryDeletion = FeatureFlags.entryDeletionEnabled
            vc.headerValueLabelColor = .insulinTintColor
        case let vc as OverrideSelectionViewController:
            if deviceManager.loopManager.settings.futureOverrideEnabled() {
                vc.scheduledOverride = deviceManager.loopManager.settings.scheduleOverride
            }
            vc.presets = deviceManager.loopManager.settings.overridePresets
            vc.glucoseUnit = statusCharts.glucose.glucoseUnit
            vc.overrideHistory = deviceManager.loopManager.overrideHistory.getEvents()
            vc.delegate = self
        case let vc as PredictionTableViewController:
            vc.deviceManager = deviceManager
        default:
            break
        }
    }

    @IBAction func unwindFromEditing(_ segue: UIStoryboardSegue) {}

    @IBAction func unwindFromSettings(_ segue: UIStoryboardSegue) {}

    @IBAction func userTappedAddCarbs() {
        presentCarbEntryScreen(nil)
    }

    /// Opens the carb editor for a mark tapped in the glucose chart. Same editor the carb
    /// list uses; the id comes back from the chart, so it is resolved against the entries
    /// the chart was last given.
    private func presentCarbEntryEditor(carbEntryID: String) {
        guard let entry = cachedChartCarbEntries.first(where: {
            BGChartModel.carbEntryID(for: $0) == carbEntryID
        }), entry.createdByCurrentApp else {
            return
        }

        let viewModel = CarbEntryViewModel(delegate: deviceManager, originalCarbEntry: entry)
        let carbEntryView = CarbEntryView(viewModel: viewModel)
            .environmentObject(deviceManager.displayGlucosePreference)
        let hostingController = DismissibleHostingController(rootView: carbEntryView, isModalInPresentation: false)
        hostingController.title = NSLocalizedString("Edit Carb Entry", comment: "Title of the carb entry editor when changing an existing entry")
        let navigationWrapper = UINavigationController(rootViewController: hostingController)
        hostingController.navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .cancel,
            target: navigationWrapper,
            action: #selector(dismissWithAnimation)
        )
        present(navigationWrapper, animated: true)
    }

    func presentCarbEntryScreen(_ activity: NSUserActivity?) {
        let navigationWrapper: UINavigationController
        if FeatureFlags.simpleBolusCalculatorEnabled && !automaticDosingStatus.automaticDosingEnabled {
            let viewModel = SimpleBolusViewModel(delegate: deviceManager, displayMealEntry: true)
            if let activity = activity {
                viewModel.restoreUserActivityState(activity)
            }
            let bolusEntryView = SimpleBolusView(viewModel: viewModel).environmentObject(deviceManager.displayGlucosePreference)
            let hostingController = DismissibleHostingController(rootView: bolusEntryView, isModalInPresentation: false)
            navigationWrapper = UINavigationController(rootViewController: hostingController)
            hostingController.navigationItem.leftBarButtonItem = UIBarButtonItem(title: NSLocalizedString("Cancel", comment: ""), style: .plain, target: navigationWrapper, action: #selector(dismissWithAnimation))
            present(navigationWrapper, animated: true)
        } else {
            let viewModel = CarbEntryViewModel(delegate: deviceManager)
            if let activity {
                viewModel.restoreUserActivityState(activity)
            }
            let carbEntryView = CarbEntryView(viewModel: viewModel)
                .environmentObject(deviceManager.displayGlucosePreference)
            let hostingController = DismissibleHostingController(rootView: carbEntryView, isModalInPresentation: false)
            present(hostingController, animated: true)
        }
        deviceManager.analyticsServicesManager.didDisplayCarbEntryScreen()
    }

    @IBAction func presentBolusScreen() {
        presentBolusEntryView()
    }
    
    @ViewBuilder
    func bolusEntryView(enableManualGlucoseEntry: Bool = false, bolusSuggestion: BolusSuggestion? = nil) -> some View {
        if FeatureFlags.simpleBolusCalculatorEnabled && !automaticDosingStatus.automaticDosingEnabled {
            SimpleBolusView(
                viewModel: SimpleBolusViewModel(
                    delegate: deviceManager,
                    displayMealEntry: false
                )
            )
            .environmentObject(deviceManager.displayGlucosePreference)
        } else {
            let viewModel: BolusEntryViewModel = {
                let viewModel = BolusEntryViewModel(
                    delegate: deviceManager,
                    screenWidth: UIScreen.main.bounds.width,
                    isManualGlucoseEntryEnabled: enableManualGlucoseEntry
                )
                viewModel.bolusSuggestion = bolusSuggestion
                
                Task { @MainActor in
                    await viewModel.generateRecommendationAndStartObserving()
                    // Starting to observe clears the entered bolus; the suggestion's dose goes in after.
                    if let bolusSuggestion {
                        viewModel.updateEnteredBolus(bolusSuggestion.units)
                    }
                }
                
                viewModel.analyticsServicesManager = deviceManager.analyticsServicesManager
                
                return viewModel
            }()
            
            BolusEntryView(viewModel: viewModel)
                .environmentObject(deviceManager.displayGlucosePreference)
        }
    }

    func presentBolusEntryView(enableManualGlucoseEntry: Bool = false, bolusSuggestion: BolusSuggestion? = nil) {
        let hostingController = DismissibleHostingController(
            content: bolusEntryView(
                enableManualGlucoseEntry: enableManualGlucoseEntry,
                bolusSuggestion: bolusSuggestion
            )
        )
        
        let navigationWrapper = UINavigationController(rootViewController: hostingController)
        hostingController.navigationItem.leftBarButtonItem = UIBarButtonItem(title: NSLocalizedString("Cancel", comment: ""), style: .plain, target: navigationWrapper, action: #selector(dismissWithAnimation))
        present(navigationWrapper, animated: true)
        deviceManager.analyticsServicesManager.didDisplayBolusScreen()
    }

    @IBAction func premealButtonTapped(_ sender: UIBarButtonItem) {
        togglePreMealMode(confirm: false)
    }
    
    func togglePreMealMode(confirm: Bool = true) {
        if preMealMode == true {
            if confirm {
                let alert = UIAlertController(title: "Disable Pre-Meal Preset?", message: "This will remove any currently applied pre-meal preset.", preferredStyle: .alert)
                alert.addCancelAction()
                alert.addAction(UIAlertAction(title: "Disable", style: .destructive, handler: { [weak self] _ in
                    self?.deviceManager.loopManager.mutateSettings { settings in
                        settings.clearOverride(matching: .preMeal)
                    }
                }))
                present(alert, animated: true)
            } else {
                deviceManager.loopManager.mutateSettings { settings in
                    settings.clearOverride(matching: .preMeal)
                }
            }
        } else {
            presentPreMealModeAlertController()
        }
    }
    
    func presentPreMealModeAlertController() {
        let vc = UIAlertController(premealDurationSelectionHandler: { duration in
            let startDate = Date()

            guard self.workoutMode != true else {
                // allow cell animation when switching between presets
                self.deviceManager.loopManager.mutateSettings { settings in
                    settings.clearOverride()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    self.deviceManager.loopManager.mutateSettings { settings in
                        settings.enablePreMealOverride(at: startDate, for: duration)
                    }
                }
                return
            }

            self.deviceManager.loopManager.mutateSettings { settings in
                settings.enablePreMealOverride(at: startDate, for: duration)
            }
        })

        present(vc, animated: true, completion: nil)
    }

    func presentCustomPresets(confirm: Bool = true) {
        if workoutMode == true {
            if confirm {
                let alert = UIAlertController(title: "Disable Preset?", message: "This will remove any currently applied preset.", preferredStyle: .alert)
                alert.addCancelAction()
                alert.addAction(UIAlertAction(title: "Disable", style: .destructive, handler: { [weak self] _ in
                    self?.deviceManager.loopManager.mutateSettings { settings in
                        settings.clearOverride()
                    }
                }))
                present(alert, animated: true)
            } else {
                deviceManager.loopManager.mutateSettings { settings in
                    settings.clearOverride()
                }
            }
        } else {
            if FeatureFlags.sensitivityOverridesEnabled {
                performSegue(withIdentifier: OverrideSelectionViewController.className, sender: workoutItem)
            } else {
                presentWorkoutModeAlertController()
            }
        }
    }
    
    func presentWorkoutModeAlertController() {
        let vc = UIAlertController(workoutDurationSelectionHandler: { duration in
            let startDate = Date()

            guard self.preMealMode != true else {
                // allow cell animation when switching between presets
                self.deviceManager.loopManager.mutateSettings { settings in
                    settings.clearOverride(matching: .preMeal)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    self.deviceManager.loopManager.mutateSettings { settings in
                        settings.enableLegacyWorkoutOverride(at: startDate, for: duration)
                    }
                }
                return
            }

            self.deviceManager.loopManager.mutateSettings { settings in
                settings.enableLegacyWorkoutOverride(at: startDate, for: duration)
            }
        })

        present(vc, animated: true, completion: nil)
    }

    @IBAction func toggleWorkoutMode(_ sender: UIBarButtonItem) {
        presentCustomPresets(confirm: false)
    }
    
    @IBAction func onSettingsTapped(_ sender: UIBarButtonItem) {
        presentSettings()
    }

    @objc private func presentWatches() {
        let hostingController = UIHostingController(rootView: WatchesView(
            onReview: { [weak self] action in
                self?.dismiss(animated: true) { self?.reviewEveningWatchSuggestion(action.id) }
            },
            onEnter: { [weak self] action in
                self?.dismiss(animated: true) { self?.enterLowWatchCarbs(action.id) }
            },
            onDone: { [weak self] in
                self?.dismiss(animated: true)
            }
        ).environmentObject(deviceManager.displayGlucosePreference))
        present(hostingController, animated: true)
    }

    @objc private func presentInsulinNeed() {
        let close: () -> Void = { [weak self] in
            self?.updateInsulinNeedItem()
            self?.dismiss(animated: true)
        }
        let hostingController = UIHostingController(rootView: InsulinNeedScreen(
            model: .forLoop(deviceManager.loopManager),
            openPresets: FeatureFlags.sensitivityOverridesEnabled ? { [weak self] in
                self?.dismiss(animated: true) {
                    self?.performSegue(withIdentifier: OverrideSelectionViewController.className, sender: self?.insulinNeedItem)
                }
            } : nil,
            onChanged: close,
            onDone: close
        ))
        present(hostingController, animated: true)
    }

    private func presentSettings() {
        deviceManager.analyticsServicesManager.didDisplaySettingsScreen()
        let deletePumpDataFunc: () -> PumpManagerViewModel.DeleteTestingDataFunc? = { [weak self] in
            (self?.deviceManager.pumpManager is TestingPumpManager) ? {
                [weak self] in self?.deviceManager.deleteTestingPumpData()
                } : nil
        }
        let deleteCGMDataFunc: () -> CGMManagerViewModel.DeleteTestingDataFunc? = { [weak self] in
            (self?.deviceManager.cgmManager is TestingCGMManager) ? {
                [weak self] in self?.deviceManager.deleteTestingCGMData()
                } : nil
        }
        let pumpViewModel = PumpManagerViewModel(
            image: { [weak self] in self?.deviceManager.pumpManager?.smallImage },
            name: { [weak self] in self?.deviceManager.pumpManager?.localizedTitle ?? "" },
            isSetUp: { [weak self] in self?.deviceManager.pumpManager?.isOnboarded == true },
            availableDevices: deviceManager.availablePumpManagers,
            deleteTestingDataFunc: deletePumpDataFunc,
            onTapped: { [weak self] in
                self?.onPumpTapped()
            },
            didTapAddDevice: { [weak self] in
                self?.addPumpManager(withIdentifier: $0.identifier)
        })

        let cgmViewModel = CGMManagerViewModel(
            image: {[weak self] in (self?.deviceManager.cgmManager as? DeviceManagerUI)?.smallImage },
            name: {[weak self] in self?.deviceManager.cgmManager?.localizedTitle ?? "" },
            isSetUp: {[weak self] in self?.deviceManager.cgmManager?.isOnboarded == true },
            availableDevices: deviceManager.availableCGMManagers,
            deleteTestingDataFunc: deleteCGMDataFunc,
            onTapped: { [weak self] in
                self?.onCGMTapped()
            },
            didTapAddDevice: { [weak self] in
                self?.addCGMManager(withIdentifier: $0.identifier)
        })
        let servicesViewModel = ServicesViewModel(showServices: FeatureFlags.includeServicesInSettingsEnabled,
                                                  availableServices: { [weak self] in self?.deviceManager.servicesManager.availableServices ?? [] },
                                                  activeServices: { [weak self] in self?.deviceManager.servicesManager.activeServices ?? [] },
                                                  delegate: self)
        let versionUpdateViewModel = VersionUpdateViewModel(supportManager: supportManager, guidanceColors: .default)
        let viewModel = SettingsViewModel(alertPermissionsChecker: alertPermissionsChecker,
                                          alertMuter: alertMuter,
                                          versionUpdateViewModel: versionUpdateViewModel,
                                          pumpManagerSettingsViewModel: pumpViewModel,
                                          cgmManagerSettingsViewModel: cgmViewModel,
                                          servicesViewModel: servicesViewModel,
                                          therapySettings: { [weak self] in self?.deviceManager.loopManager.therapySettings ?? TherapySettings() },
                                          sensitivityOverridesEnabled: FeatureFlags.sensitivityOverridesEnabled,
                                          initialDosingEnabled: deviceManager.loopManager.settings.dosingEnabled,
                                          isClosedLoopAllowed: automaticDosingStatus.$isAutomaticDosingAllowed,
                                          automaticDosingStrategy: deviceManager.loopManager.settings.automaticDosingStrategy,
                                          availableSupports: supportManager.availableSupports,
                                          isOnboardingComplete: onboardingManager.isComplete,
                                          therapySettingsViewModelDelegate: deviceManager,
                                          delegate: self)
        let hostingController = DismissibleHostingController(
            rootView: SettingsView(viewModel: viewModel, localizedAppNameAndVersion: supportManager.localizedAppNameAndVersion)
                .environmentObject(deviceManager.displayGlucosePreference)
                .environment(\.appName, Bundle.main.bundleDisplayName),
            isModalInPresentation: false)
        present(hostingController, animated: true)
    }

    private func onPumpTapped() {
        guard var settingsViewController = deviceManager.pumpManager?.settingsViewController(bluetoothProvider: deviceManager.bluetoothProvider, colorPalette: .default, allowDebugFeatures: FeatureFlags.allowDebugFeatures, allowedInsulinTypes: deviceManager.allowedInsulinTypes) else {
            // assert?
            return
        }
        settingsViewController.pumpManagerOnboardingDelegate = deviceManager
        settingsViewController.completionDelegate = self
        show(settingsViewController, sender: self)
    }

    private func onCGMTapped() {
        guard let cgmManager = deviceManager.cgmManager as? CGMManagerUI else {
            // assert?
            return
        }

        var settings = cgmManager.settingsViewController(bluetoothProvider: deviceManager.bluetoothProvider, displayGlucosePreference: deviceManager.displayGlucosePreference, colorPalette: .default, allowDebugFeatures: FeatureFlags.allowDebugFeatures)
        settings.cgmManagerOnboardingDelegate = deviceManager
        settings.completionDelegate = self
        show(settings, sender: self)
    }

    private func automaticDosingStatusChanged(_ automaticDosingEnabled: Bool) {
        updatePresetModeAvailability(automaticDosingEnabled: automaticDosingEnabled)
        hudView?.loopCompletionHUD.loopIconClosed = automaticDosingEnabled
        hudView?.loopCompletionHUD.closedLoopDisallowedLocalizedDescription = deviceManager.closedLoopDisallowedLocalizedDescription
        homeStatusModel.isClosedLoop = automaticDosingEnabled
    }

    // MARK: - HUDs

    @IBOutlet var hudView: StatusBarHUDView? {
        didSet {
            guard let hudView = hudView, hudView != oldValue else {
                return
            }

            let statusTapGestureRecognizer = UITapGestureRecognizer(target: self, action: #selector(showLoopCompletionMessage(_:)))
            hudView.loopCompletionHUD.addGestureRecognizer(statusTapGestureRecognizer)
            hudView.loopCompletionHUD.accessibilityHint = NSLocalizedString("Shows last loop error", comment: "Loop Completion HUD accessibility hint")

            let pumpStatusTapGestureRecognizer = UITapGestureRecognizer(target: self, action: #selector(pumpStatusTapped(_:)))
            hudView.pumpStatusHUD.addGestureRecognizer(pumpStatusTapGestureRecognizer)

            let cgmStatusTapGestureRecognizer = UITapGestureRecognizer(target: self, action: #selector(cgmStatusTapped(_:)))
            hudView.cgmStatusHUD.addGestureRecognizer(cgmStatusTapGestureRecognizer)

            configurePumpManagerHUDViews()
            configureCGMManagerHUDViews()

            // when HUD view is initialized, update loop completion HUD (e.g., icon and last loop completed)
            hudView.loopCompletionHUD.stateColors = .loopStatus
            hudView.loopCompletionHUD.loopIconClosed = automaticDosingStatus.automaticDosingEnabled
            hudView.loopCompletionHUD.lastLoopCompleted = deviceManager.loopManager.lastLoopCompleted

            hudView.cgmStatusHUD.stateColors = .cgmStatus
            hudView.cgmStatusHUD.tintColor = .label
            hudView.pumpStatusHUD.stateColors = .pumpStatus
            hudView.pumpStatusHUD.tintColor = .insulinTintColor

            refreshContext.update(with: .status)
            log.debug("[reloadData] after hudView loaded")
            reloadData()
        }
    }

    private func configurePumpManagerHUDViews() {
        if let hudView = hudView {
            hudView.removePumpManagerProvidedView()
            if let pumpManagerHUDProvider = deviceManager.pumpManagerHUDProvider {
                if let view = pumpManagerHUDProvider.createHUDView() {
                    addPumpManagerViewToHUD(view)
                }
                pumpManagerHUDProvider.visible = active && onscreen
            }
            hudView.pumpStatusHUD.presentStatusHighlight(deviceManager.pumpStatusHighlight)
            hudView.pumpStatusHUD.lifecycleProgress = deviceManager.pumpLifecycleProgress
        } else {
            // The pod tile shows the pump manager's own view (the reservoir), as the HUD did.
            if let pumpManagerHUDProvider = deviceManager.pumpManagerHUDProvider {
                let view = pumpManagerHUDProvider.createHUDView()
                view?.stateColors = .pumpStatus
                homeStatusModel.pumpHUDView = view
                pumpManagerHUDProvider.visible = active && onscreen
            } else {
                homeStatusModel.pumpHUDView = nil
            }
        }
        updateHomeDevices()
    }

    private func configureCGMManagerHUDViews() {
        if let hudView = hudView {
            hudView.cgmStatusHUD.presentStatusHighlight(deviceManager.cgmStatusHighlight)
            hudView.cgmStatusHUD.lifecycleProgress = deviceManager.cgmLifecycleProgress
        }
        updateHomeDevices()
    }

    // MARK: - Home cards

    /// What tapping the cards at the top does: the same as tapping the HUD did.
    private func configureHomeStatusModel() {
        let model = homeStatusModel
        model.isClosedLoop = automaticDosingStatus.automaticDosingEnabled
        model.lastLoopCompleted = deviceManager.loopManager.lastLoopCompleted
        model.onLoopTapped = { [weak self] in
            self?.presentHomeLoopCompletionMessage()
        }
        let cgmTapped: () -> Void = { [weak self] in
            guard let self else { return }
            self.executeHUDTapAction(self.deviceManager.didTapOnCGMStatus(), from: nil)
        }
        model.onGlucoseTapped = cgmTapped
        model.onSensorTapped = cgmTapped
        model.onPumpTapped = { [weak self] in
            guard let self else { return }
            self.executeHUDTapAction(self.deviceManager.didTapOnPumpStatus(self.homeStatusModel.pumpHUDView), from: nil)
        }
        model.onInsulinTapped = { [weak self] in
            self?.performSegue(withIdentifier: InsulinDeliveryTableViewController.className, sender: nil)
        }
        model.onCarbsTapped = { [weak self] in
            self?.performSegue(withIdentifier: CarbAbsorptionViewController.className, sender: nil)
        }
        model.onForecastTapped = { [weak self] in
            guard let self, self.automaticDosingStatus.automaticDosingEnabled || !FeatureFlags.simpleBolusCalculatorEnabled else { return }
            self.performSegue(withIdentifier: PredictionTableViewController.className, sender: nil)
        }
    }

    private func presentHomeLoopCompletionMessage() {
        let message = LoopCompletionHUDView.loopCompletionMessage(
            lastLoopCompleted: deviceManager.loopManager.lastLoopCompleted,
            isClosedLoop: automaticDosingStatus.automaticDosingEnabled,
            closedLoopDisallowedLocalizedDescription: deviceManager.closedLoopDisallowedLocalizedDescription
        )
        presentLoopCompletionMessage(title: message.title, message: message.message)
    }

    /// Fills the cards at the top from the managers and the last reload.
    private func updateHomeStatus(eventualGlucose: GlucoseValue?) {
        let model = homeStatusModel
        model.lastLoopCompleted = deviceManager.loopManager.lastLoopCompleted
        model.isClosedLoop = automaticDosingStatus.automaticDosingEnabled
        model.glucoseUnitText = BGChartGlucoseDisplay.unit.localizedShortUnitString

        if let latest = deviceManager.glucoseStore.latestGlucose {
            let valueMGDL = latest.quantity.doubleValue(for: .milligramsPerDeciliter)
            let display = deviceManager.glucoseDisplay(for: latest)
            var valueText = BGChartGlucoseDisplay.string(fromMGDL: valueMGDL)
            switch display?.glucoseRangeCategory {
            case .belowRange?:
                valueText = NSLocalizedString("LOW", comment: "String displayed instead of a glucose value below the CGM range")
            case .aboveRange?:
                valueText = NSLocalizedString("HIGH", comment: "String displayed instead of a glucose value above the CGM range")
            default:
                break
            }
            model.glucose = HomeStatusModel.Glucose(
                valueText: valueText,
                valueMGDL: valueMGDL,
                rangeColor: nil,
                trendSymbol: display?.trendType?.symbol,
                deltaText: HomeStatusModel.deltaText(latestDate: latest.startDate, latestMGDL: valueMGDL, samples: cachedChartGlucoseSamples),
                date: latest.startDate,
                isManual: latest.wasUserEntered && !latest.isDisplayOnly
            )
        } else {
            model.glucose = nil
        }

        let unitsFormatter = NumberFormatter()
        unitsFormatter.numberStyle = .decimal
        unitsFormatter.minimumFractionDigits = 1
        unitsFormatter.maximumFractionDigits = 1
        model.insulinOnBoardText = currentInsulinOnBoard.flatMap { unitsFormatter.string(from: NSNumber(value: $0)) }.map {
            String(format: NSLocalizedString("%@ U", comment: "Status screen: active insulin, e.g. 1.4 U (1: amount)"), $0)
        }
        model.carbsOnBoardText = currentCarbsOnBoard.flatMap {
            carbFormatter.string(from: HKQuantity(unit: .gram(), doubleValue: $0.rounded()))
        }
        model.eventualGlucoseText = eventualGlucose.map {
            BGChartGlucoseDisplay.string(fromMGDL: $0.quantity.doubleValue(for: .milligramsPerDeciliter))
        }

        updateHomeDevices()
    }

    /// The sensor and pod tiles: name, picture, time left and what the devices report.
    private func updateHomeDevices() {
        let now = Date()

        let cgmManager = deviceManager.cgmManager
        var sensor = HomeStatusModel.Device(title: NSLocalizedString("Sensor", comment: "Title of the sensor tile on the status screen"),
                                            image: (cgmManager as? CGMManagerUI)?.smallImage,
                                            symbolName: "sensor.tag.radiowaves.forward.fill")
        if cgmManager?.pluginIdentifier.lowercased().contains("g7") == true {
            sensor.assetName = "dexcom_g7"
        }
        if cgmManager != nil, let start = lastSensorStart {
            let lifecycle = DeviceLifecycle.sensor(cgmPluginIdentifier: cgmManager?.pluginIdentifier, startedAt: start)
            // A start long past the sensor's end is one the store missed the next of.
            if now < lifecycle.graceEnd.addingTimeInterval(.hours(24)) {
                sensor.lifecycle = lifecycle
            }
        }
        if let progress = deviceManager.cgmLifecycleProgress {
            sensor.managerProgress = progress.percentComplete
            sensor.managerProgressColor = progress.progressState.color
        }
        sensor.highlight = deviceManager.cgmStatusHighlight.map {
            HomeStatusModel.Highlight(message: $0.localizedMessage, image: $0.image, color: $0.state.color)
        }
        sensor.badge = deviceManager.cgmStatusBadge.map { HomeStatusModel.Badge(image: $0.image, color: $0.state.color) }

        let pumpManager = deviceManager.pumpManager
        let isOmnipod = pumpManager?.pluginIdentifier.lowercased().contains("omni") == true
        var pump = HomeStatusModel.Device(title: isOmnipod
                                            ? NSLocalizedString("Pod", comment: "Title of the pod tile on the status screen")
                                            : NSLocalizedString("Infusion set", comment: "Title of the pump tile on the status screen, for a pump that is not an Omnipod"),
                                          image: (pumpManager as? PumpManagerUI)?.smallImage,
                                          symbolName: "cross.vial.fill")
        if pumpManager != nil, let start = lastPumpChange {
            let lifecycle = DeviceLifecycle.pump(isOmnipod: isOmnipod, startedAt: start)
            if now < lifecycle.graceEnd.addingTimeInterval(.hours(24)) {
                pump.lifecycle = lifecycle
            }
        }
        if let progress = deviceManager.pumpLifecycleProgress {
            pump.managerProgress = progress.percentComplete
            pump.managerProgressColor = progress.progressState.color
        }
        pump.highlight = deviceManager.pumpStatusHighlight.map {
            HomeStatusModel.Highlight(message: $0.localizedMessage, image: $0.image, color: $0.state.color)
        }
        pump.badge = deviceManager.pumpStatusBadge.map { HomeStatusModel.Badge(image: $0.image, color: $0.state.color) }
        if isOmnipod {
            pump.assetName = "omnipod"
        }
        if pumpManager != nil {
            // Omnipod only reports what is left below 50 U; a reading from before the last
            // change belongs to the old pod. Without one the tile says «50+ U», as LoopFollow does.
            var units: Double?
            if let last = deviceManager.doseStore.lastReservoirValue,
               last.startDate > (lastPumpChange ?? .distantPast),
               now.timeIntervalSince(last.startDate) < .hours(24) {
                units = last.unitVolume
            }
            pump.reservoir = HomeStatusModel.Reservoir(units: units)
        }

        if homeStatusModel.sensor != sensor {
            homeStatusModel.sensor = sensor
        }
        if homeStatusModel.pump != pump {
            homeStatusModel.pump = pump
        }
    }

    /// The basal rate running now: a temp basal's, nothing while suspended, else the schedule's.
    private static func currentBasalRate(deliveryState: PumpManagerStatus.BasalDeliveryState?, schedule: BasalRateSchedule?, at date: Date) -> Double? {
        switch deliveryState {
        case .none:
            return nil
        case .tempBasal(let dose)? where dose.endDate > date:
            return dose.unitsPerHour
        case .suspending?, .suspended?:
            return 0
        default:
            return schedule?.value(at: date)
        }
    }

    /// "0,45 U/hr".
    private static func basalRateText(_ rate: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 2
        let number = formatter.string(from: NSNumber(value: rate)) ?? String(rate)
        return String(format: NSLocalizedString("%@ U/hr", comment: "Status screen: the basal rate running now (1: rate)"), number)
    }

    /// Height of the cards at the top at the table's width, so the chart can take the rest.
    private var homeHeaderHeight: CGFloat {
        fittingHeight(of: homeHeaderSizingController, fallback: 300)
    }

    private var homeStatsHeight: CGFloat {
        fittingHeight(of: homeStatsSizingController, fallback: 100)
    }

    private func fittingHeight<Content: View>(of controller: UIHostingController<Content>, fallback: CGFloat) -> CGFloat {
        let width = tableView.bounds.width - 2 * HomeLayout.horizontalMargin
        guard width > 0 else { return fallback }
        // Measured with the text size in use, which the off-screen controller does not see.
        controller.traitOverrides.preferredContentSizeCategory = traitCollection.preferredContentSizeCategory
        let size = controller.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        return ceil(size.height) + 2 * HomeLayout.verticalMargin
    }

    /// The full statistics for the last 24 hours, from "More" on the time-in-range card.
    private func presentFullStatistics() {
        let hostingController = UIHostingController(rootView: HomeFullStatsView(model: statsDisplayModel, onDone: { [weak self] in
            self?.dismiss(animated: true)
        }))
        if let sheet = hostingController.sheetPresentationController {
            sheet.detents = [.medium()]
            sheet.prefersGrabberVisible = true
        }
        present(hostingController, animated: true)
    }

    private func addPumpManagerViewToHUD(_ view: BaseHUDView) {
        if let hudView = hudView {
            view.stateColors = .pumpStatus
            hudView.addPumpManagerProvidedHUDView(view)
        }
    }

    @objc private func showLoopCompletionMessage(_: Any) {
        guard let loopCompletionMessage = hudView?.loopCompletionHUD.loopCompletionMessage else { return }
        presentLoopCompletionMessage(title: loopCompletionMessage.title, message: loopCompletionMessage.message)
    }

    private func presentLoopCompletionMessage(title: String, message: String) {
        let action = UIAlertAction(title: NSLocalizedString("Dismiss", comment: "The button label of the action used to dismiss an error alert"),
                                   style: .default)
        let alertController = UIAlertController(title: title,
                                                message: message,
                                                preferredStyle: .alert)
        alertController.addAction(action)
        present(alertController, animated: true)
    }

    @objc private func showLastError(_: Any) {
        let error: Error?
        // First, check whether we have a device error after the most recent completion date
        if let deviceError = deviceManager.lastError,
            deviceError.date > (hudView?.loopCompletionHUD.lastLoopCompleted ?? .distantPast)
        {
            error = deviceError.error
        } else if let lastLoopError = lastLoopError {
            error = lastLoopError
        } else {
            error = nil
        }
        if let error = error {
            let alertController = UIAlertController(with: error)
            let manualLoopAction = UIAlertAction(title: NSLocalizedString("Retry", comment: "The button text for attempting a manual loop"), style: .default, handler: { _ in
                self.deviceManager.refreshDeviceData()
            })
            alertController.addAction(manualLoopAction)
            present(alertController, animated: true)
        }
    }

    @objc private func pumpStatusTapped(_ sender: UIGestureRecognizer) {
        if let pumpStatusView = sender.view as? PumpStatusHUDView {
            executeHUDTapAction(deviceManager.didTapOnPumpStatus(pumpStatusView.pumpManagerProvidedHUD), from: sender.view)
        }
    }

    @objc private func cgmStatusTapped( _ sender: UIGestureRecognizer) {
        executeHUDTapAction(deviceManager.didTapOnCGMStatus(), from: sender.view)
    }

    private func executeHUDTapAction(_ action: HUDTapAction?, from sourceView: UIView?) {
        guard let action = action else {
            return
        }

        switch action {
        case .presentViewController(let vc):
            var completionNotifyingVC = vc
            completionNotifyingVC.completionDelegate = self
            present(completionNotifyingVC, animated: true, completion: nil)
        case .openAppURL(let url):
            UIApplication.shared.open(url)
        case .setupNewCGM:
            addNewCGMManager(from: sourceView)
        case .setupNewPump:
            addNewPumpManager(from: sourceView)
        default:
            return
        }
    }

    private func addNewPumpManager(from sourceView: UIView?) {
        let availablePumpManagers = deviceManager.availablePumpManagers

        switch availablePumpManagers.count {
        case 1:
            if let availablePumpManager = availablePumpManagers.first {
                addPumpManager(withIdentifier: availablePumpManager.identifier)
            }
        default:
            let alert = UIAlertController(availablePumpManagers: availablePumpManagers) { [weak self] (identifier) in
                self?.addPumpManager(withIdentifier: identifier)
            }
            alert.popoverPresentationController?.sourceView = sourceView ?? view
            alert.popoverPresentationController?.sourceRect = sourceView?.bounds ?? view.bounds
            present(alert, animated: true, completion: nil)
        }
    }

    private func addNewCGMManager(from sourceView: UIView?) {
        let availableCGMManagers = deviceManager.availableCGMManagers

        switch availableCGMManagers.count {
        case 1:
            if let availableCGMManager = availableCGMManagers.first {
                addCGMManager(withIdentifier: availableCGMManager.identifier)
            }
        default:
            let alert = UIAlertController(availableCGMManagers: availableCGMManagers) { [weak self] identifier in
                self?.addCGMManager(withIdentifier: identifier)
            }
            alert.popoverPresentationController?.sourceView = sourceView ?? view
            alert.popoverPresentationController?.sourceRect = sourceView?.bounds ?? view.bounds
            present(alert, animated: true, completion: nil)
        }
    }


    // MARK: - Debug Scenarios and Simulated Core Data

    var lastOrientation: UIDeviceOrientation?
    var rotateCount = 0
    let maxRotationsToTrigger = 6
    var rotateTimer: Timer?
    let rotateTimerTimeout = TimeInterval.seconds(2)
    private func maybeOpenDebugMenu() {
        guard FeatureFlags.allowDebugFeatures else {
            return
        }
        // Opens the debug menu if you rotate the phone 6 times (or back & forth 3 times), each rotation within 2 secs.
        if lastOrientation != UIDevice.current.orientation {
            if UIDevice.current.orientation == .portrait && rotateCount >= maxRotationsToTrigger-1 {
                presentDebugMenu()
                rotateCount = 0
                rotateTimer?.invalidate()
                rotateTimer = nil
            } else {
                rotateTimer?.invalidate()
                rotateTimer = Timer.scheduledTimer(withTimeInterval: rotateTimerTimeout, repeats: false) { [weak self] _ in
                    self?.rotateCount = 0
                    self?.rotateTimer?.invalidate()
                    self?.rotateTimer = nil
                }
                rotateCount += 1
            }
        }
        lastOrientation = UIDevice.current.orientation
    }

    private func presentDebugMenu() {
        guard FeatureFlags.allowDebugFeatures else {
            return
        }

        let actionSheet = UIAlertController(title: "Debug", message: nil, preferredStyle: .actionSheet)
        if FeatureFlags.scenariosEnabled {
            actionSheet.addAction(UIAlertAction(title: "Scenarios", style: .default) { _ in
                DispatchQueue.main.async {
                    self.presentScenarioSelector()
                }
            })
        }
        if FeatureFlags.simulatedCoreDataEnabled {
            actionSheet.addAction(UIAlertAction(title: "Simulated Core Data", style: .default) { _ in
                self.presentSimulatedCoreDataMenu()
            })
        }
        actionSheet.addAction(UIAlertAction(title: "Remove Exports Directory", style: .default) { _ in
            if let error = self.deviceManager.removeExportsDirectory() {
                self.presentError(error)
            }
        })
        if FeatureFlags.mockTherapySettingsEnabled {
            actionSheet.addAction(UIAlertAction(title: "Mock Therapy Settings", style: .default) { _ in
                let therapySettings = TherapySettings.mockTherapySettings
                self.deviceManager.loopManager.mutateSettings { settings in
                    settings.glucoseTargetRangeSchedule = therapySettings.glucoseTargetRangeSchedule
                    settings.preMealTargetRange = therapySettings.correctionRangeOverrides?.preMeal
                    settings.legacyWorkoutTargetRange = therapySettings.correctionRangeOverrides?.workout
                    settings.suspendThreshold = therapySettings.suspendThreshold
                    settings.maximumBolus = therapySettings.maximumBolus
                    settings.maximumBasalRatePerHour = therapySettings.maximumBasalRatePerHour
                    settings.insulinSensitivitySchedule = therapySettings.insulinSensitivitySchedule
                    settings.carbRatioSchedule = therapySettings.carbRatioSchedule
                    settings.basalRateSchedule = therapySettings.basalRateSchedule
                    settings.defaultRapidActingModel = therapySettings.defaultRapidActingModel
                }
            })
        }
        actionSheet.addAction(UIAlertAction(title: "Crash the App", style: .destructive) { _ in
            fatalError("Test Crash")
        })
        actionSheet.addAction(UIAlertAction(title: "Delete CGM Manager", style: .destructive) { _ in
            self.deviceManager.cgmManager?.delete() { }
        })

        actionSheet.addCancelAction()
        present(actionSheet, animated: true)
    }

    private func presentScenarioSelector() {
        guard FeatureFlags.scenariosEnabled else {
            fatalError("\(#function) should be invoked only when scenarios are enabled")
        }

        let vc = TestingScenariosTableViewController(scenariosManager: testingScenariosManager)
        present(UINavigationController(rootViewController: vc), animated: true)
    }

    private func addScenarioStepGestureRecognizers() {
        if FeatureFlags.scenariosEnabled {
            let leftSwipe = UISwipeGestureRecognizer(target: self, action: #selector(stepActiveScenarioForward))
            leftSwipe.direction = .left
            let rightSwipe = UISwipeGestureRecognizer(target: self, action: #selector(stepActiveScenarioBackward))
            rightSwipe.direction = .right

            if let toolBar = navigationController?.toolbar {
                toolBar.addGestureRecognizer(leftSwipe)
                toolBar.addGestureRecognizer(rightSwipe)
            }
        }
    }

    private func presentSimulatedCoreDataMenu() {
        guard FeatureFlags.simulatedCoreDataEnabled else {
            fatalError("\(#function) should be invoked only when simulated core data is enabled")
        }

        let actionSheet = UIAlertController(title: "Simulated Core Data", message: nil, preferredStyle: .actionSheet)
        actionSheet.addAction(UIAlertAction(title: "Generate Simulated Historical", style: .default) { _ in
            self.presentConfirmation(actionSheetMessage: "All existing Core Data older than 24 hours will be purged before generating new simulated historical Core Data. Are you sure?", actionTitle: "Generate Simulated Historical") {
                self.generateSimulatedHistoricalCoreData()
            }
        })
        actionSheet.addAction(UIAlertAction(title: "Purge Historical", style: .default) { _ in
            self.presentConfirmation(actionSheetMessage: "All existing Core Data older than 24 hours will be purged. Are you sure?", actionTitle: "Purge Historical") {
                self.purgeHistoricalCoreData()
            }
        })
        actionSheet.addCancelAction()
        present(actionSheet, animated: true)
    }

    private func generateSimulatedHistoricalCoreData() {
        guard FeatureFlags.simulatedCoreDataEnabled else {
            fatalError("\(#function) should be invoked only when simulated core data is enabled")
        }

        presentActivityIndicator(title: "Simulated Core Data", message: "Generating simulated historical...") { dismissActivityIndicator in
            self.deviceManager.purgeHistoricalCoreData() { error in
                DispatchQueue.main.async {
                    if let error = error {
                        dismissActivityIndicator()
                        self.presentError(error)
                        return
                    }

                    self.deviceManager.generateSimulatedHistoricalCoreData() { error in
                        DispatchQueue.main.async {
                            dismissActivityIndicator()
                            if let error = error {
                                self.presentError(error)
                            }
                        }
                    }
                }
            }
        }
    }

    private func purgeHistoricalCoreData() {
        guard FeatureFlags.simulatedCoreDataEnabled else {
            fatalError("\(#function) should be invoked only when simulated core data is enabled")
        }

        presentActivityIndicator(title: "Simulated Core Data", message: "Purging historical...") { dismissActivityIndicator in
            self.deviceManager.purgeHistoricalCoreData() { error in
                DispatchQueue.main.async {
                    dismissActivityIndicator()
                    if let error = error {
                        self.presentError(error)
                    }
                }
            }
        }
    }

    private func presentConfirmation(actionSheetMessage: String, actionTitle: String, handler: @escaping () -> Void) {
        let actionSheet = UIAlertController(title: nil, message: actionSheetMessage, preferredStyle: .actionSheet)
        actionSheet.addAction(UIAlertAction(title: actionTitle, style: .destructive) { _ in handler() })
        actionSheet.addCancelAction()
        present(actionSheet, animated: true)
    }

    private func presentError(_ error: Error, handler: (() -> Void)? = nil) {
        let alert = UIAlertController(title: "Error", message: "An error occurred: \(String(describing: error))", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in handler?() })
        present(alert, animated: true)
    }

    private func presentActivityIndicator(title: String, message: String, completion: @escaping (@escaping () -> Void) -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addActivityIndicator()
        present(alert, animated: true) { completion { alert.dismiss(animated: true) } }
    }

    @objc private func stepActiveScenarioForward() {
        testingScenariosManager.stepActiveScenarioForward { _ in }
    }

    @objc private func stepActiveScenarioBackward() {
        testingScenariosManager.stepActiveScenarioBackward { _ in }
    }
}

extension UIAlertController {
    func addActivityIndicator() {
        let frame = CGRect(x: 0, y: 0, width: 40, height: 40)
        let activityIndicator = UIActivityIndicatorView(frame: frame)
        activityIndicator.style = .default
        activityIndicator.startAnimating()
        let viewController = UIViewController()
        viewController.preferredContentSize = frame.size
        viewController.view.addSubview(activityIndicator)
        setValue(viewController, forKey: "contentViewController")
    }
}

extension StatusTableViewController: CompletionDelegate {
    func completionNotifyingDidComplete(_ object: CompletionNotifying) {
        if let vc = object as? UIViewController {
            if presentedViewController === vc {
                dismiss(animated: true, completion: nil)
            } else {
                vc.dismiss(animated: true, completion: nil)
            }
        }
    }
}

extension StatusTableViewController: PumpManagerStatusObserver {
    func pumpManager(_ pumpManager: PumpManager, didUpdate status: PumpManagerStatus, oldStatus: PumpManagerStatus) {
        dispatchPrecondition(condition: .onQueue(.main))
        log.default("PumpManager:%{public}@ did update status", String(describing: type(of: pumpManager)))

        basalDeliveryState = status.basalDeliveryState
        bolusState = status.bolusState

        refreshContext.update(with: .status)
        reloadData(animated: true)
    }
}

extension StatusTableViewController: CGMManagerStatusObserver {
    func cgmManager(_ manager: CGMManager, didUpdate status: CGMManagerStatus) {
        refreshContext.update(with: .status)
        reloadData(animated: true)
    }
}

extension StatusTableViewController: DoseProgressObserver {
    func doseProgressReporterDidUpdate(_ doseProgressReporter: DoseProgressReporter) {

        updateBolusProgress()

        if doseProgressReporter.progress.isComplete {
            // Bolus ended
            self.bolusProgressReporter = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: {
                self.bolusState = .noBolus
                self.reloadData(animated: true)
            })
        }
    }
}

extension StatusTableViewController: OverrideSelectionViewControllerDelegate {
    func overrideSelectionViewController(_ vc: OverrideSelectionViewController, didUpdatePresets presets: [TemporaryScheduleOverridePreset]) {
        deviceManager.loopManager.mutateSettings { settings in
            settings.overridePresets = presets
        }
    }

    func overrideSelectionViewController(_ vc: OverrideSelectionViewController, didConfirmOverride override: TemporaryScheduleOverride) {
        deviceManager.loopManager.mutateSettings { settings in
            settings.scheduleOverride = override
        }
    }

    func overrideSelectionViewController(_ vc: OverrideSelectionViewController, didConfirmPreset preset: TemporaryScheduleOverridePreset) {
        let intent = EnableOverridePresetIntent()
        intent.overrideName = preset.name

        let interaction = INInteraction(intent: intent, response: nil)
        interaction.identifier = preset.id.uuidString
        interaction.groupIdentifier = preset.name
        interaction.donate { (error) in
            if let error = error {
                os_log(.error, "Failed to donate intent: %{public}@", String(describing: error))
            }
        }
        deviceManager.loopManager.mutateSettings { settings in
            settings.scheduleOverride = preset.createOverride(enactTrigger: .local)
        }
    }

    func overrideSelectionViewController(_ vc: OverrideSelectionViewController, didCancelOverride override: TemporaryScheduleOverride) {
        deviceManager.loopManager.mutateSettings { settings in
            settings.scheduleOverride = nil
        }
    }
}

extension StatusTableViewController: AddEditOverrideTableViewControllerDelegate {
    func addEditOverrideTableViewController(_ vc: AddEditOverrideTableViewController, didSaveOverride override: TemporaryScheduleOverride) {
        deviceManager.loopManager.mutateSettings { settings in
            settings.scheduleOverride = override
        }
    }

    func addEditOverrideTableViewController(_ vc: AddEditOverrideTableViewController, didCancelOverride override: TemporaryScheduleOverride) {
        deviceManager.loopManager.mutateSettings { settings in
            settings.scheduleOverride = nil
        }
    }
}

extension StatusTableViewController {
    fileprivate func addCGMManager(withIdentifier identifier: String) {
        switch deviceManager.setupCGMManager(withIdentifier: identifier) {
        case .failure(let error):
            log.error("Failure to setup CGM manager with identifier '%{public}@': %{public}@", identifier, String(describing: error))
        case .success(let success):
            switch success {
            case .userInteractionRequired(var setupViewController):
                setupViewController.cgmManagerOnboardingDelegate = deviceManager
                setupViewController.completionDelegate = self
                show(setupViewController, sender: self)
            case .createdAndOnboarded:
                log.default("CGM manager with identifier '%{public}@' created and onboarded", identifier)
            }
        }
    }
}

extension StatusTableViewController {
    fileprivate func addPumpManager(withIdentifier identifier: String) {
        guard let maximumBasalRate = deviceManager.loopManager.settings.maximumBasalRatePerHour,
              let maxBolus = deviceManager.loopManager.settings.maximumBolus,
              let basalSchedule = deviceManager.loopManager.settings.basalRateSchedule else
        {
            log.error("Failure to setup pump manager: incomplete settings")
            return
        }
        
        let settings = PumpManagerSetupSettings(maxBasalRateUnitsPerHour: maximumBasalRate,
                                                maxBolusUnits: maxBolus,
                                                basalSchedule: basalSchedule)
        switch deviceManager.setupPumpManagerUI(withIdentifier: identifier, initialSettings: settings) {
        case .failure(let error):
            log.error("Failure to setup pump manager with identifier '%{public}@': %{public}@", identifier, String(describing: error))
        case .success(let success):
            switch success {
            case .userInteractionRequired(var setupViewController):
                setupViewController.pumpManagerOnboardingDelegate = deviceManager
                setupViewController.completionDelegate = self
                show(setupViewController, sender: self)
            case .createdAndOnboarded:
                log.default("Pump manager with identifier '%{public}@' created and onboarded", identifier)
            }
        }
    }
}

extension StatusTableViewController: BluetoothObserver {
    func bluetoothDidUpdateState(_ state: BluetoothState) {
        refreshContext.update(with: .status)
        reloadData(animated: true)
    }
}

// MARK: - SettingsViewModel delegation
extension StatusTableViewController: SettingsViewModelDelegate {
    var closedLoopDescriptiveText: String? {
        return deviceManager.closedLoopDisallowedLocalizedDescription
    }

    func dosingEnabledChanged(_ value: Bool) {
        deviceManager.loopManager.mutateSettings { settings in
            settings.dosingEnabled = value
        }
    }
    
    func dosingStrategyChanged(_ strategy: AutomaticDosingStrategy) {
        self.deviceManager.loopManager.mutateSettings { settings in
            settings.automaticDosingStrategy = strategy
        }
    }
}

// MARK: - Services delegation

extension StatusTableViewController: ServicesViewModelDelegate {
    func addService(withIdentifier identifier: String) {
        switch deviceManager.servicesManager.setupService(withIdentifier: identifier) {
        case .failure(let error):
            log.default("Failure to setup service with identifier '%{public}@': %{public}@", identifier, String(describing: error))
        case .success(let success):
            switch success {
            case .userInteractionRequired(var setupViewController):
                setupViewController.serviceOnboardingDelegate = deviceManager.servicesManager
                setupViewController.completionDelegate = self
                show(setupViewController, sender: self)
            case .createdAndOnboarded:
                log.default("Service with identifier '%{public}@' created and onboarded", identifier)
            }
        }
    }

    func gotoService(withIdentifier identifier: String) {
        guard let serviceUI = deviceManager.servicesManager.activeServices.first(where: { $0.pluginIdentifier == identifier }) as? ServiceUI else {
            return
        }
        showServiceSettings(serviceUI)
    }

    fileprivate func showServiceSettings(_ serviceUI: ServiceUI) {
        var settingsViewController = serviceUI.settingsViewController(colorPalette: .default)
        settingsViewController.serviceOnboardingDelegate = deviceManager.servicesManager
        settingsViewController.completionDelegate = self
        show(settingsViewController, sender: self)
    }
}

private extension UITableViewCell {
    // Without a top status bar, the banner runs to the top edge and the display corners round it.
    func applyFullBleedBackground() {
        backgroundConfiguration?.backgroundInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 5, trailing: 0)
        backgroundConfiguration?.cornerRadius = 0
    }
}
