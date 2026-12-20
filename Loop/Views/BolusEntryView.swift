//
//  BolusEntryView.swift
//  Loop
//
//  Created by Michael Pangburn on 7/17/20.
//  Copyright © 2020 LoopKit Authors. All rights reserved.
//

import Combine
import HealthKit
import SwiftUI
import LoopKit
import LoopKitUI
import LoopUI


struct BolusEntryView: View {
    @EnvironmentObject private var displayGlucosePreference: DisplayGlucosePreference
    @Environment(\.dismissAction) var dismiss
    @Environment(\.appName) var appName
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.insulinTintColor) private var insulinTintColor

    @ObservedObject var viewModel: BolusEntryViewModel

    @State private var enteredBolusString = ""
    @State private var isInteractingWithChart = false
    @State private var editedBolusAmount = false
    /// «Log Dose», opened from the pen insulin row.
    @State private var showingPenDose = false

    @FocusState private var bolusFieldFocused: Bool

    private var accessoryClearance: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 72 : 52
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                List {
                    self.chartSection
                    self.summarySection
                    if viewModel.isAIDoseAdviceAvailable {
                        self.aiDoseAdviceSection
                    }
                    if viewModel.manualDoseDelegate != nil {
                        self.penDoseSection
                    }
                }
                .insetGroupedListStyle()
                // Dragging the list takes the keyboard down, as does "Done" above it.
                .scrollDismissesKeyboard(.interactively)
                
            }
            .navigationBarTitle(self.title)
            .supportedInterfaceOrientations(.portrait)
            .alert(item: self.$viewModel.activeAlert, content: self.alert(for:))
            .sheet(isPresented: $showingPenDose) { penDoseSheet }
            .onAppear {
                // Opened for a suggestion: its dose is in the field, ready to change.
                if let suggestion = viewModel.bolusSuggestion, !editedBolusAmount {
                    editedBolusAmount = true
                    enteredBolusStringBinding.wrappedValue = viewModel.formatBolusAmount(suggestion.units)
                }
            }
            .onDisappear {
                viewModel.setAIDoseAdviceOpen(false)
                viewModel.aiDosePrefetch?.task.cancel()
                viewModel.aiDosePrefetch = nil
            }
            .onReceive(viewModel.$recommendedBolus.dropFirst()) { _ in
                DispatchQueue.main.async {
                    viewModel.aiDoseInputsDidChange()
                    viewModel.prefetchAIDoseAdvice()
                }
            }
            .onReceive(viewModel.$activeNotice.dropFirst()) { _ in
                DispatchQueue.main.async { viewModel.aiDoseInputsDidChange() }
            }
            .onReceive(self.viewModel.$recommendedBolus) { recommendation in
                // If the recommendation changes, and the user has not edited the bolus amount, update the bolus amount
                let amount = recommendation?.doubleValue(for: .internationalUnit()) ?? 0
                if !editedBolusAmount {
                    var newEnteredBolusString: String
                    if amount == 0 {
                        newEnteredBolusString = ""
                    } else {
                        newEnteredBolusString = viewModel.formatBolusAmount(amount)
                    }
                    enteredBolusStringBinding.wrappedValue = newEnteredBolusString
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if bolusFieldFocused {
                    // Reserve space so the toolbar doesn’t overlap the field
                    Color.clear.frame(height: accessoryClearance)
                } else {
                    actionArea
                }
            }
        }
    }
    
    private var title: Text {
        if viewModel.potentialCarbEntry == nil {
            return Text("Bolus", comment: "Title for bolus entry screen")
        }
        return Text("Meal Bolus", comment: "Title for bolus entry screen when also entering carbs")
    }

    private var chartSection: some View {
        Section {
            VStack(spacing: 8) {
                HStack(spacing: 0) {
                    activeCarbsLabel
                    Spacer(minLength: 8)
                    activeInsulinLabel
                }

                // Use a ZStack to allow horizontally clipping the predicted glucose chart,
                // without clipping the point label on highlight, which draws outside the view's bounds.
                ZStack(alignment: .topLeading) {
                    Text("Glucose", comment: "Title for predicted glucose chart on bolus screen")
                        .font(.subheadline)
                        .bold()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .opacity(isInteractingWithChart ? 0 : 1)

                    predictedGlucoseChart
                        .padding(.horizontal, -4)
                        .padding(.top, UIFont.preferredFont(forTextStyle: .subheadline).lineHeight + 8) // Leave space for the 'Glucose' label + spacing
                        .clipped()
                }
                .frame(height: ceil(UIScreen.main.bounds.height / 4))

                if !FeatureFlags.usePositiveMomentumAndRCForManualBoluses {
                    Divider()
                    Button(action: {
                        viewModel.activeAlert = .forecastInfo
                    }) {
                        HStack {
                            Text("Forecasted blood glucose may still be higher than target range.")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Image(systemName: "info.circle")
                                .font(.system(size: 25))
                                .foregroundColor(.accentColor)
                        }
                    }
                    .buttonStyle(PlainButtonStyle())
                }

            }
            .padding(.top, 12)
            .padding(.bottom, 8)
        }
    }

    @ViewBuilder
    private var activeCarbsLabel: some View {
        LabeledQuantity(
            label: Text("Active Carbs", comment: "Title describing quantity of still-absorbing carbohydrates"),
            quantity: viewModel.activeCarbs,
            unit: .gram()
        )
    }
    
    @ViewBuilder
    private var activeInsulinLabel: some View {
        LabeledQuantity(
            label: Text("Active Insulin", comment: "Title describing quantity of still-absorbing insulin"),
            quantity: viewModel.activeInsulin,
            unit: .internationalUnit(),
            maxFractionDigits: 2
        )
    }

    private var predictedGlucoseChart: some View {
        PredictedGlucoseChartView(
            chartManager: viewModel.chartManager,
            glucoseUnit: displayGlucosePreference.unit,
            glucoseValues: viewModel.glucoseValues,
            predictedGlucoseValues: viewModel.predictedGlucoseValues,
            targetGlucoseSchedule: viewModel.targetGlucoseSchedule,
            preMealOverride: viewModel.preMealOverride,
            scheduleOverride: viewModel.scheduleOverride,
            dateInterval: viewModel.chartDateInterval,
            isInteractingWithChart: $isInteractingWithChart
        )
    }

    private var summarySection: some View {
        Section {
            VStack(spacing: 16) {
                titleText
                    .bold()
                    .frame(maxWidth: .infinity, alignment: .leading)

                if viewModel.isManualGlucoseEntryEnabled {
                    ManualGlucoseEntryRow(quantity: $viewModel.manualGlucoseQuantity)
                } else if viewModel.potentialCarbEntry != nil {
                    potentialCarbEntryRow
                } else {
                    recommendedBolusRow
                }

                if let suggestion = viewModel.bolusSuggestion {
                    Label {
                        Text(suggestion.reason).font(.footnote).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "sparkles").foregroundColor(.purple)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.top, 8)
            
            if viewModel.isManualGlucoseEntryEnabled && viewModel.potentialCarbEntry != nil {
                potentialCarbEntryRow
            }

            if viewModel.isManualGlucoseEntryEnabled || viewModel.potentialCarbEntry != nil {
                recommendedBolusRow
            }

            bolusEntryRow
        }
    }
    
    /// Insulin given with a pen while the pod may not be delivering: written down, so Loop counts
    /// it as active insulin and does not give it again.
    private var penDoseSection: some View {
        Section {
            Button {
                bolusFieldFocused = false
                showingPenDose = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "syringe")
                        .font(.title3)
                        .foregroundColor(insulinTintColor)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Gave insulin with a pen?", comment: "Bolus screen: button to log insulin given by pen")
                            .foregroundColor(.primary)
                        Text("Log it here, so Loop counts it and does not give it again.", comment: "Bolus screen: what logging insulin given by pen does")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(Color(.tertiaryLabel))
                }
                .padding(.vertical, 4)
            }
            .accessibilityIdentifier("penDoseButton")
        }
    }

    @ViewBuilder
    private var penDoseSheet: some View {
        if let delegate = viewModel.manualDoseDelegate {
            NavigationView {
                ManualEntryDoseView(viewModel: ManualEntryDoseViewModel(delegate: delegate))
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(String(localized: "Cancel", comment: "Button to close the pen insulin screen without logging")) {
                                showingPenDose = false
                            }
                        }
                    }
            }
            .environmentObject(displayGlucosePreference)
            // Logged: back to the bolus screen, which now counts the insulin.
            .environment(\.dismissAction, { showingPenDose = false })
        }
    }

    /// Its own section, so it sits apart from Loop's recommendation and the bolus field.
    private var aiDoseAdviceSection: some View {
        AIDoseAdviceSection(viewModel: viewModel) { advice in
            editedBolusAmount = true
            enteredBolusStringBinding.wrappedValue = advice.units > 0 ? viewModel.formatBolusAmount(advice.units) : ""
            viewModel.didAcceptAIDoseAdvice(advice)
        }
    }

    private var titleText: Text {
        return Text("Bolus Summary", comment: "Title for card displaying carb entry and bolus recommendation")
    }

    private var glucoseFormatter: NumberFormatter {
        QuantityFormatter(for: displayGlucosePreference.unit).numberFormatter
    }


    @ViewBuilder
    private var potentialCarbEntryRow: some View {
        if viewModel.carbEntryAmountAndEmojiString != nil && viewModel.carbEntryDateAndAbsorptionTimeString != nil {
            HStack {
                Text("Carb Entry", comment: "Label for carb entry row on bolus screen")

                Text(viewModel.carbEntryAmountAndEmojiString!)
                    .foregroundColor(Color(.carbTintColor))
                    .modifier(LabelBackground())

                Spacer()

                Text(viewModel.carbEntryDateAndAbsorptionTimeString!)
                    .foregroundColor(Color(.secondaryLabel))
            }

            if let summary = viewModel.fatProteinBoostSummary {
                Text(summary)
                    .font(.footnote)
                    .foregroundColor(Color(.secondaryLabel))
            }
        }
    }

    private var recommendedBolusRow: some View {
        HStack {
            Text("Recommended Bolus", comment: "Label for recommended bolus row on bolus screen")
            Spacer()
            HStack(alignment: .firstTextBaseline) {
                Text(viewModel.recommendedBolusString)
                    .font(.title)
                    .foregroundColor(Color(.label))
                bolusUnitsLabel
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func didBeginEditing() {
        if !editedBolusAmount {
            enteredBolusStringBinding.wrappedValue = ""
            editedBolusAmount = true
        }
    }

    private var bolusEntryRow: some View {
        HStack {
            Text("Bolus", comment: "Label for bolus entry row on bolus screen")
            Spacer()
            HStack(alignment: .firstTextBaseline) {
                TextField(viewModel.formatBolusAmount(0.0), text: enteredBolusStringBinding)
                    .keyboardType(.decimalPad)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .font(.title)
                    .multilineTextAlignment(.trailing)
                    .foregroundColor(.loopAccent)
                    .focused($bolusFieldFocused)
                    .onChange(of: bolusFieldFocused) { focused in
                        if focused {
                            didBeginEditing()
                        }
                    }
                    .onChange(of: enteredBolusString) { newValue in
                        if newValue.count > 5 {
                            enteredBolusString = String(newValue.prefix(5))
                            viewModel.updateEnteredBolus(enteredBolusString)
                        }
                    }
                    .toolbar {
                        ToolbarItemGroup(placement: .keyboard) {
                            Spacer()
                            Button("Done") { bolusFieldFocused = false }
                        }
                    }
                bolusUnitsLabel
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var bolusUnitsLabel: some View {
        Text(QuantityFormatter(for: .internationalUnit()).localizedUnitStringWithPlurality())
            .foregroundColor(Color(.secondaryLabel))
    }

    private var enteredBolusStringBinding: Binding<String> {
        Binding(
            get: { enteredBolusString },
            set: { newValue in
                viewModel.updateEnteredBolus(newValue)
                enteredBolusString = newValue
            }
        )
    }

    private var actionArea: some View {
        VStack(spacing: 0) {
            if let dose = viewModel.doseFromElsewhere {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    WarningView(
                        title: Text(ManualDoseText.warningTitle(dose, now: context.date)),
                        caption: Text(ManualDoseText.warningCaption(dose)),
                        severity: .critical
                    )
                }
                .padding([.top, .horizontal])
                .transition(AnyTransition.opacity.combined(with: .move(edge: .bottom)))
            }

            if viewModel.isNoticeVisible {
                warning(for: viewModel.activeNotice!)
                    .padding([.top, .horizontal])
                    .transition(AnyTransition.opacity.combined(with: .move(edge: .bottom)))
            }

            if viewModel.isManualGlucosePromptVisible {
                enterManualGlucoseButton
                    .transition(AnyTransition.opacity.combined(with: .move(edge: .bottom)))
            }

            actionButton
        }
        // The button's own padding is enough above the home indicator; the bar's background
        // runs to the bottom edge so no strip of the list shows under it.
        .background(Color(.secondarySystemGroupedBackground).shadow(radius: 5).ignoresSafeArea(edges: .bottom))
    }

    private func warning(for notice: BolusEntryViewModel.Notice) -> some View {
        switch notice {
        case .predictedGlucoseBelowSuspendThreshold(suspendThreshold: let suspendThreshold):
            let suspendThresholdString = displayGlucosePreference.format(suspendThreshold)
            return WarningView(
                title: Text("No Bolus Recommended", comment: "Title for bolus screen notice when no bolus is recommended"),
                caption: Text("Your glucose is below or predicted to go below your glucose safety limit, \(suspendThresholdString).", comment: "Caption for bolus screen notice when no bolus is recommended due to prediction dropping below glucose safety limit")
            )
        case .staleGlucoseData:
            return WarningView(
                title: Text("No Recent Glucose Data", comment: "Title for bolus screen notice when glucose data is missing or stale"),
                caption: Text("Enter a blood glucose from a meter for a recommended bolus amount.", comment: "Caption for bolus screen notice when glucose data is missing or stale")
            )
        case .futureGlucoseData:
            return WarningView(
                title: Text("Invalid Future Glucose", comment: "Title for bolus screen notice when glucose data is in the future"),
                caption: Text("Check your device time and/or remove any invalid data from Apple Health.", comment: "Caption for bolus screen notice when glucose data is in the future")
            )
        case .stalePumpData:
            return WarningView(
                title: Text("No Recent Pump Data", comment: "Title for bolus screen notice when pump data is missing or stale"),
                caption: Text(String(format: NSLocalizedString("Your pump data is stale. %1$@ cannot recommend a bolus amount.", comment: "Caption for bolus screen notice when pump data is missing or stale"), appName)),
                severity: .critical
            )
        case .predictedGlucoseInRange, .glucoseBelowTarget:
            return WarningView(
                title: Text("No Bolus Recommended", comment: "Title for bolus screen notice when no bolus is recommended"),
                caption: Text("Based on your predicted glucose, no bolus is recommended.", comment: "Caption for bolus screen notice when no bolus is recommended for the predicted glucose")
            )
        }
    }
            
    private var enterManualGlucoseButton: some View {
        Button(
            action: {
                withAnimation {
                    self.viewModel.isManualGlucoseEntryEnabled = true
                }
            },
            label: { Text("Enter Fingerstick Glucose", comment: "Button text prompting manual glucose entry on bolus screen") }
        )
        .buttonStyle(ActionButtonStyle(viewModel.primaryButton == .manualGlucoseEntry ? .primary : .secondary))
        .padding([.top, .horizontal])
    }

    private var actionButton: some View {
        Button<Text>(
            action: {
                if self.viewModel.actionButtonAction == .enterBolus {
                    self.bolusFieldFocused = true
                } else {
                    Task {
                        if await self.viewModel.didPressActionButton() {
                            dismiss()
                        }
                    }
                }
            },
            label: {
                switch viewModel.actionButtonAction {
                case .saveWithoutBolusing:
                    return Text("Save without Bolusing", comment: "Button text to save carbs and/or manual glucose entry without a bolus")
                case .saveAndDeliver:
                    return Text("Save Carbs & Deliver", comment: "Button text to save carbs and/or manual glucose entry and deliver a bolus")
                case .enterBolus:
                    return Text("Enter Bolus", comment: "Button text to begin entering a bolus")
                case .deliver:
                    return Text("Deliver", comment: "Button text to deliver a bolus")
                }
            }
        )
        .buttonStyle(ActionButtonStyle(viewModel.primaryButton == .actionButton ? .primary : .secondary))
        .disabled(viewModel.enacting)
        .padding([.horizontal, .top])
        // The home indicator's own space is below this; a little more is enough.
        .padding(.bottom, 4)
    }

    private func alert(for alert: BolusEntryViewModel.Alert) -> SwiftUI.Alert {
        switch alert {
        case .recommendationChanged:
            return SwiftUI.Alert(
                title: Text("Bolus Recommendation Updated", comment: "Alert title for an updated bolus recommendation"),
                message: Text("The bolus recommendation has updated. Please reconfirm the bolus amount.", comment: "Alert message for an updated bolus recommendation")
            )
        case .maxBolusExceeded:
            guard let maximumBolusAmountString = viewModel.maximumBolusAmountString else {
                fatalError("Impossible to exceed max bolus without a configured max bolus")
            }
            return SwiftUI.Alert(
                title: Text("Exceeds Maximum Bolus", comment: "Alert title for a maximum bolus validation error"),
                message: Text("The maximum bolus amount is \(maximumBolusAmountString) U.", comment: "Alert message for a maximum bolus validation error (1: max bolus value)")
            )
        case .bolusTooSmall:
            return SwiftUI.Alert(
                title: Text("Bolus Too Small", comment: "Alert title for a bolus too small validation error"),
                message: Text("The bolus amount entered is smaller than the minimum deliverable.", comment: "Alert message for a bolus too small validation error")
            )
        case .noPumpManagerConfigured:
            return SwiftUI.Alert(
                title: Text("No Pump Configured", comment: "Alert title for a missing pump error"),
                message: Text("A pump must be configured before a bolus can be delivered.", comment: "Alert message for a missing pump error")
            )
        case .noMaxBolusConfigured:
            return SwiftUI.Alert(
                title: Text("No Maximum Bolus Configured", comment: "Alert title for a missing maximum bolus setting error"),
                message: Text("The maximum bolus setting must be configured before a bolus can be delivered.", comment: "Alert message for a missing maximum bolus setting error")
            )
        case .carbEntryPersistenceFailure:
            return SwiftUI.Alert(
                title: Text("Unable to Save Carb Entry", comment: "Alert title for a carb entry persistence error"),
                message: Text("An error occurred while trying to save your carb entry.", comment: "Alert message for a carb entry persistence error")
            )
        case .manualGlucoseEntryOutOfAcceptableRange:
            let acceptableLowerBound = displayGlucosePreference.format(LoopConstants.validManualGlucoseEntryRange.lowerBound)
            let acceptableUpperBound = displayGlucosePreference.format(LoopConstants.validManualGlucoseEntryRange.upperBound)
            return SwiftUI.Alert(
                title: Text("Glucose Entry Out of Range", comment: "Alert title for a manual glucose entry out of range error"),
                message: Text("A manual glucose entry must be between \(acceptableLowerBound) and \(acceptableUpperBound)", comment: "Alert message for a manual glucose entry out of range error")
            )
        case .manualGlucoseEntryPersistenceFailure:
            return SwiftUI.Alert(
                title: Text("Unable to Save Manual Glucose Entry", comment: "Alert title for a manual glucose entry persistence error"),
                message: Text("An error occurred while trying to save your manual glucose entry.", comment: "Alert message for a manual glucose entry persistence error")
            )
        case .glucoseNoLongerStale:
            return SwiftUI.Alert(
                title: Text("Glucose Data Now Available", comment: "Alert title when glucose data returns while on bolus screen"),
                message: Text("An updated bolus recommendation is available.", comment: "Alert message when glucose data returns while on bolus screen")
            )
        case .doseFromElsewhere:
            let units = viewModel.enteredBolusAmountString
            let message = viewModel.doseFromElsewhere.map { ManualDoseText.confirmMessage($0, units: units, now: Date()) } ?? ""
            return SwiftUI.Alert(
                title: Text("A dose was just given from somewhere else", comment: "Title of the alert before a bolus on top of a remote bolus or a dose by the evening watch"),
                message: Text(message),
                primaryButton: .destructive(Text("Give Anyway", comment: "Button that delivers the bolus on top of a dose from somewhere else")) {
                    viewModel.confirmDoseFromElsewhere()
                    Task {
                        if await viewModel.didPressActionButton() {
                            dismiss()
                        }
                    }
                },
                secondaryButton: .cancel(Text("Don't Give", comment: "Button that cancels the bolus when a dose was just given from somewhere else"))
            )
        case .forecastInfo:
            return SwiftUI.Alert(
                title: Text("Forecasted Glucose", comment: "Title for forecast explanation modal on bolus view"),
                message: Text("The bolus dosing algorithm uses a more conservative estimate of forecasted blood glucose than what is used to adjust your basal rate.\n\nAs a result, your forecasted blood glucose after a bolus may still be higher than your target range.", comment: "Forecast explanation modal on bolus view")
            )
        }
    }
}

struct LabeledQuantity: View {
    var label: Text
    var quantity: HKQuantity?
    var unit: HKUnit
    var maxFractionDigits: Int?

    var body: some View {
        HStack(spacing: 4) {
            label
                .bold()
            valueText
                .foregroundColor(Color(.secondaryLabel))
                .fixedSize(horizontal: true, vertical: false)
        }
        .accessibilityElement(children: .combine)
        .font(.subheadline)
        .modifier(LabelBackground())
    }

    var valueText: Text {
        guard let quantity = quantity else {
            return Text(verbatim: "– –")
        }
        
        let formatter = QuantityFormatter(for: unit)

        if let maxFractionDigits = maxFractionDigits {
            formatter.numberFormatter.maximumFractionDigits = maxFractionDigits
        }

        guard let string = formatter.string(from: quantity) else {
            assertionFailure("Unable to format \(String(describing: quantity)) \(unit)")
            return Text(verbatim: "")
        }

        return Text(string)
    }
}

struct LabelBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(.systemGray6))
            )
    }
}
