//
//  CarbEntryView.swift
//  Loop
//
//  Created by Noah Brauner on 7/19/23.
//  Copyright © 2023 LoopKit Authors. All rights reserved.
//

import SwiftUI
import LoopKit
import LoopKitUI
import HealthKit

struct CarbEntryView: View, HorizontalSizeClassOverride {
    @EnvironmentObject private var displayGlucosePreference: DisplayGlucosePreference
    @Environment(\.dismissAction) private var dismiss
    @Environment(\.carbTintColor) private var carbTintColor

    @ObservedObject var viewModel: CarbEntryViewModel
        
    @State private var expandedRow: Row?
    
    @State private var showHowAbsorptionTimeWorks = false
    @State private var showAddFavoriteFood = false
    @State private var showFavoriteFoodPicker = false
    @State private var showFatProteinEditor = false
    @State private var isKeyboardShown = false
    @State private var showEmojiPicker = false
    @FocusState private var isCarbFieldFocused: Bool
    private static let mainCardID = "mainCard"
    @State private var showsTimeWheel = false
    @State private var showsAbsorptionWheel = false
    
    private let isNewEntry: Bool

    init(viewModel: CarbEntryViewModel) {
        // Deliberately no starting focus: raising the keyboard on open hid the favorite foods,
        // which is the faster way to fill this screen in.
        isNewEntry = viewModel.originalCarbEntry == nil
        self.viewModel = viewModel
    }
    
    var body: some View {
        if isNewEntry {
            NavigationView {
                let title = NSLocalizedString("carb-entry-title-add", value: "Add Carb Entry", comment: "The title of the view controller to create a new carb entry")
                content
                    .navigationBarTitle(title, displayMode: .inline)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) {
                            dismissButton
                        }
                        
                        ToolbarItem(placement: .navigationBarTrailing) {
                            continueButton
                        }
                    }
                
            }
        }
        else {
            content
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        continueButton
                    }
                }
        }
    }
    
    private var content: some View {
        ZStack {
            Color(.systemGroupedBackground)
                .edgesIgnoringSafeArea(.all)
            
            ScrollViewReader { scrollProxy in
            ScrollView {
                warningsCard

                // Asking about carbs first: type the food, ask or take a photo.
                if viewModel.mealEstimator != nil {
                    MealEstimateCard(
                        viewModel: viewModel,
                        onSaveFavorite: canSaveFavoriteFoods ? saveAsFavoriteFood : nil
                    )
                    .padding(.top, 8)
                }

                // Then the usual foods: one tap fills in the whole entry.
                if canSaveFavoriteFoods, !viewModel.favoriteFoods.isEmpty {
                    usualFoodsCard
                        .padding(.top, viewModel.mealEstimator != nil ? 16 : 8)
                }

                VStack(spacing: 0) {
                    mainCard
                    // Room for the floating "Done" above the keyboard, so it covers nothing.
                    Color.clear.frame(height: isKeyboardShown ? 56 : 0)
                }
                .id(Self.mainCardID)
                .padding(.top, 16)

                if isKeyboardShown {
                    // Out of the keyboard's way; the bar below comes back when it closes.
                    continueActionButton
                }
                
                let isBolusViewActive = Binding(get: { viewModel.bolusViewModel != nil }, set: { _, _ in viewModel.bolusViewModel = nil })
                NavigationLink(destination: bolusView, isActive: isBolusViewActive) {
                    EmptyView()
                }
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibility(hidden: true)
            }
            .safeAreaInset(edge: .bottom) {
                if !isKeyboardShown {
                    continueActionButton
                        .background(.bar)
                }
            }
            // Dragging the screen takes the keyboard down, as do "Done" above it and a tap
            // anywhere that is not a text field.
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: isCarbFieldFocused) { isFocused in
                guard isFocused else { return }
                // The whole card above the keyboard, once the keyboard is up: the amount with
                // the time, the absorption and the name that go with it.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        scrollProxy.scrollTo(Self.mainCardID, anchor: .bottom)
                    }
                }
            }
            }
        }
        .background(KeyboardDismissOnTapOutside())
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button(action: KeyboardDoneBar.dismissKeyboard) {
                    Text("Done", comment: "Button above the keyboard that puts the keyboard away")
                        .fontWeight(.semibold)
                }
            }
        }
        .keyboardDoneBar()
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            isKeyboardShown = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isKeyboardShown = false
        }
        .alert(item: $viewModel.alert, content: alert(for:))
        .sheet(isPresented: $showAddFavoriteFood, onDismiss: clearExpandedRow) {
            AddEditFavoriteFoodView(name: viewModel.foodName, carbsQuantity: $viewModel.carbsQuantity.wrappedValue, foodType: $viewModel.foodType.wrappedValue, absorptionTime: $viewModel.absorptionTime.wrappedValue, folders: viewModel.favoriteFoodFolders, onSave: onFavoriteFoodSave(_:))
        }
        .sheet(isPresented: $showFavoriteFoodPicker, onDismiss: viewModel.reloadFavoriteFoods) {
            FavoriteFoodPickerView(
                sections: viewModel.favoriteFoodSections,
                selectedFood: viewModel.selectedFavoriteFood,
                selectedPortionID: viewModel.selectedPortionID,
                carbFormatter: viewModel.carbFormatter,
                absorptionTimeFormatter: viewModel.absorptionTimeFormatter,
                onSelect: { food, portion in
                    viewModel.selectFavoriteFood(food, portion: portion)
                    showFavoriteFoodPicker = false
                },
                onEdited: viewModel.reloadFavoriteFoods
            )
        }
        .sheet(isPresented: $showHowAbsorptionTimeWorks) {
            HowAbsorptionTimeWorksView()
        }
        .sheet(isPresented: $showFatProteinEditor) {
            FatProteinBoostEditorView(
                boost: viewModel.fatProteinBoost,
                isDeclined: viewModel.isFatProteinBoostDeclined,
                carbs: viewModel.carbsQuantity ?? 0,
                onDone: viewModel.setFatProtein(_:declined:)
            )
            .environmentObject(displayGlucosePreference)
        }
    }
    
    /// The amount large in the middle, with the time and the absorption under it as two
    /// buttons; each opens its own setting under them. There is no food type: the absorption
    /// time is what Loop uses, and the emoji is chosen with the name below.
    private var mainCard: some View {
        VStack(spacing: 12) {
            BigCarbField(quantity: $viewModel.carbsQuantity, unit: viewModel.preferredCarbUnit, isFocused: $isCarbFieldFocused)

            HStack(spacing: 10) {
                detailButton(systemImage: "clock", text: timeString, row: .time)
                detailButton(systemImage: "hourglass", text: absorptionString, row: .absorptionTime)
            }

            if expandedRow == .time {
                CardSectionDivider()

                MealTimeRow(date: $viewModel.time, isFocused: $showsTimeWheel, minimumDate: viewModel.minimumDate, maximumDate: viewModel.maximumDate)
                    .transition(.opacity)
            }

            if expandedRow == .absorptionTime {
                CardSectionDivider()

                absorptionPresets
                    .transition(.opacity)

                AbsorptionTimePickerRow(absorptionTime: $viewModel.absorptionTime, isFocused: $showsAbsorptionWheel, validDurationRange: viewModel.absorptionRimesRange, showHowAbsorptionTimeWorks: $showHowAbsorptionTimeWorks)
                    .transition(.opacity)
            }

            if UserDefaults.standard.fatProteinBoostSettings.isEnabled {
                CardSectionDivider()

                FatProteinBoostRow(boost: viewModel.fatProteinBoost, isDeclined: viewModel.isFatProteinBoostDeclined) {
                    expandedRow = nil
                    showFatProteinEditor = true
                }
                .padding(.bottom, 2)
            }

            CardSectionDivider()

            nameSection
        }
        .padding(.vertical, 14)
        .padding(.horizontal)
        .background(CardBackground())
        .padding(.horizontal)
        .animation(.easeInOut(duration: 0.2), value: expandedRow)
    }

    private func detailButton(systemImage: String, text: String, row: Row) -> some View {
        let isOpen = expandedRow == row
        return Button(action: { expandedRow = isOpen ? nil : row }) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                Text(text)
                    .monospacedDigit()
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
                    .foregroundColor(.secondary)
            }
            .font(.body.weight(.medium))
            .foregroundColor(isOpen ? .accentColor : .primary)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isOpen ? Color.accentColor.opacity(0.14) : Color(.tertiarySystemFill))
            )
        }
        .buttonStyle(.plain)
    }

    /// Loop's three absorption times as buttons, with the wheel under them for anything else.
    private var absorptionPresets: some View {
        let presets: [(String, TimeInterval)] = [
            (String(localized: "Fast", comment: "Button choosing the fast absorption time on the carb entry screen"), viewModel.defaultAbsorptionTimes.fast),
            (String(localized: "Medium", comment: "Button choosing the medium absorption time on the carb entry screen"), viewModel.defaultAbsorptionTimes.medium),
            (String(localized: "Slow", comment: "Button choosing the slow absorption time on the carb entry screen"), viewModel.defaultAbsorptionTimes.slow)
        ]
        return HStack(spacing: 8) {
            ForEach(presets, id: \.1) { title, duration in
                let isChosen = abs(viewModel.absorptionTime - duration) < 60
                Button(action: {
                    viewModel.absorptionTime = duration
                    viewModel.absorptionTimeWasEdited = true
                }) {
                    VStack(spacing: 1) {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                        Text(Self.durationFormatter.string(from: duration) ?? "")
                            .font(.caption)
                            .foregroundColor(isChosen ? .accentColor : .secondary)
                    }
                    .foregroundColor(isChosen ? .accentColor : .primary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(isChosen ? Color.accentColor.opacity(0.14) : Color(.tertiarySystemFill))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(isChosen ? Color.accentColor : .clear, lineWidth: 1.5)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var timeString: String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        if Calendar.current.isDateInToday(viewModel.time) {
            formatter.dateStyle = .none
        } else {
            formatter.dateStyle = .short
            formatter.doesRelativeDateFormatting = true
        }
        return formatter.string(from: viewModel.time)
    }

    private var absorptionString: String {
        Self.durationFormatter.string(from: viewModel.absorptionTime) ?? ""
    }

    /// "3 t" and "30 min", as the absorption row writes them.
    private static let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute]
        formatter.unitsStyle = .short
        return formatter
    }()

    // MARK: - Name and emoji

    /// The name and emoji, at the bottom of the amount's card. Both are optional but always
    /// there. The emoji is chosen from a list of food emojis. Once the meal is not already a
    /// favorite, it offers to save it as one.
    private var nameSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button(action: { showEmojiPicker = true }) {
                    Group {
                        if emoji.wrappedValue.isEmpty {
                            Image(systemName: "face.smiling")
                                .font(.title3)
                                .foregroundColor(.secondary)
                                .overlay(alignment: .bottomTrailing) {
                                    Image(systemName: "plus.circle.fill")
                                        .font(.caption2)
                                        .foregroundColor(.accentColor)
                                        .background(Circle().fill(Color(.systemBackground)))
                                        .offset(x: 5, y: 4)
                                }
                        } else {
                            Text(emoji.wrappedValue)
                                .font(.title2)
                        }
                    }
                    .frame(width: 60, height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(.tertiarySystemFill))
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Emoji", comment: "Accessibility label of the emoji field on the carb entry screen"))

                TextField(String(localized: "Name (optional)", comment: "Placeholder of the meal name field on the carb entry screen"), text: $viewModel.foodName)
                    .font(.body)
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(.tertiarySystemFill))
                    )
            }

            if canSaveFavoriteFoods, !viewModel.saveFavoriteFoodButtonDisabled {
                Button(action: saveAsFavoriteFood) {
                    Label(saveFavoriteTitle, systemImage: "star")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.top, 2)
            }
        }
        .sheet(isPresented: $showEmojiPicker) {
            FoodEmojiPicker(selected: emoji.wrappedValue) { picked in
                emoji.wrappedValue = picked
                showEmojiPicker = false
            }
        }
    }

    private var saveFavoriteTitle: String {
        let name = viewModel.foodName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            return String(localized: "Save as favorite food", comment: "Button label for saving current carb entry as a new Favorite Food")
        }
        return String(format: String(localized: "Save “%@” as a favorite?", comment: "Suggestion under the meal name to save the meal as a favorite food (1: the meal's name)"), name)
    }

    /// The meal's emoji: at most two, the last ones typed, or the one tapped.
    private var emoji: Binding<String> {
        Binding(
            get: { viewModel.usesCustomFoodType ? viewModel.foodType : viewModel.selectedDefaultAbsorptionTimeEmoji },
            set: { newValue in
                viewModel.foodType = String(newValue.suffix(2))
                viewModel.usesCustomFoodType = true
            }
        )
    }

    private var canSaveFavoriteFoods: Bool {
        isNewEntry && FeatureFlags.allowExperimentalFeatures
    }

    @ViewBuilder
    private var bolusView: some View {
        if let viewModel = viewModel.bolusViewModel {
            BolusEntryView(viewModel: viewModel)
                .environmentObject(displayGlucosePreference)
                .environment(\.dismissAction, dismiss)
        }
    }
    
    private func clearExpandedRow() {
        self.expandedRow = nil
    }
}

// MARK: - Warnings & Alerts
extension CarbEntryView {
    private var warningsCard: some View {
        ForEach(Array(viewModel.warnings).sorted(by: { $0.priority < $1.priority })) { warning in
            warningView(for: warning)
                .padding(.vertical, 8)
                .padding(.horizontal)
                .background(CardBackground())
                .padding(.horizontal)
                .padding(.top, 8)
        }
    }
    
    private func warningView(for warning: CarbEntryViewModel.Warning) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(triangleColor(for: warning))
            
            Text(warningText(for: warning))
                .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    
    private func triangleColor(for warning: CarbEntryViewModel.Warning) -> Color {
        switch warning {
        case .entryIsMissedMeal:
            return .critical
        case .overrideInProgress:
            return .warning
        }
    }
    
    private func warningText(for warning: CarbEntryViewModel.Warning) -> String {
        switch warning {
        case .entryIsMissedMeal:
            return NSLocalizedString("Loop has detected an missed meal and estimated its size. Edit the carb amount to match the amount of any carbs you may have eaten.", comment: "Warning displayed when user is adding a meal from an missed meal notification")
        case .overrideInProgress:
            return NSLocalizedString("An active override is modifying your carb ratio and insulin sensitivity. If you don't want this to affect your bolus calculation and projected glucose, consider turning off the override.", comment: "Warning to ensure the carb entry is accurate during an override")
        }
    }
    
    private func alert(for alert: CarbEntryViewModel.Alert) -> SwiftUI.Alert {
        switch alert {
        case .maxQuantityExceded:
            let message = String(
                format: NSLocalizedString("The maximum allowed amount is %@ grams.", comment: "Alert body displayed for quantity greater than max (1: maximum quantity in grams)"),
                NumberFormatter.localizedString(from: NSNumber(value: viewModel.maxCarbEntryQuantity.doubleValue(for: viewModel.preferredCarbUnit)), number: .none)
            )
            let okMessage = NSLocalizedString("com.loudnate.LoopKit.errorAlertActionTitle", value: "OK", comment: "The title of the action used to dismiss an error alert")
            return SwiftUI.Alert(
                title: Text("Large Meal Entered", comment: "Title of the warning shown when a large meal was entered"),
                message: Text(message),
                dismissButton: .cancel(Text(okMessage), action: viewModel.clearAlert)
            )
        case .warningQuantityValidation:
            let message = String(
                format: NSLocalizedString("Did you intend to enter %1$@ grams as the amount of carbohydrates for this meal?", comment: "Alert body when entered carbohydrates is greater than threshold (1: entered quantity in grams)"),
                NumberFormatter.localizedString(from: NSNumber(value: viewModel.carbsQuantity ?? 0), number: .none)
            )
            return SwiftUI.Alert(
                title: Text("Large Meal Entered", comment: "Title of the warning shown when a large meal was entered"),
                message: Text(message),
                primaryButton: .default(Text("No, edit amount", comment: "The title of the action used when rejecting the the amount of carbohydrates entered."), action: viewModel.clearAlert),
                secondaryButton: .cancel(Text("Yes", comment: "The title of the action used when confirming entered amount of carbohydrates."), action: viewModel.clearAlertAndContinueToBolus)
            )
        }
    }
}

// MARK: - Favorite Foods Card
extension CarbEntryView {
    /// The six foods he eats most, as tiles of three across, with a full-width "All favorites"
    /// button under them opening the whole searchable list.
    private var usualFoodsCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("WHAT HE USUALLY EATS", comment: "The section title for the favorite foods at the top of the carb entry screen")
                .font(.footnote)
                .foregroundColor(.secondary)
                .padding(.horizontal, 26)

            VStack(spacing: 8) {
                quickPickGrid

                Button(action: { showFavoriteFoodPicker = true }) {
                    HStack(spacing: 6) {
                        Image(systemName: "list.bullet")
                        Text("All favorites", comment: "Full-width button under the usual foods opening the searchable list of all favorite foods")
                        Spacer()
                        Image(systemName: "chevron.forward")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.secondary)
                    }
                    .font(.body.weight(.medium))
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(.tertiarySystemFill))
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundColor(.accentColor)
            }
            .padding(8)
            .background(CardBackground())
            .padding(.horizontal)
        }
    }

    /// One tap applies a favorite. Foods saved with several amounts open a short menu of those
    /// amounts instead, so a "slice" can be logged as a whole, a half or a quarter. Only the
    /// foods eaten most lately are here (`FavoriteFoodUsage`); the rest are under "All".
    private var quickPickGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
            ForEach(viewModel.quickPickFavorites.prefix(6)) { food in
                if food.hasMultiplePortions {
                    Menu {
                        portionMenuItems(for: food)
                    } label: {
                        tile(for: food)
                    }
                }
                else {
                    Button(action: { viewModel.toggleFavoriteFood(food) }) {
                        tile(for: food)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func tile(for food: StoredFavoriteFood) -> some View {
        let isSelected = viewModel.isSelected(food)
        let detail: String
        if isSelected, let portion = viewModel.selectedPortion {
            detail = portion.carbsString(formatter: viewModel.carbFormatter)
        } else if food.hasMultiplePortions {
            detail = String(format: String(localized: "%lld sizes", comment: "Number of serving sizes shown on a favorite food chip (1: number of serving sizes)"), food.portions.count)
        } else {
            detail = food.defaultPortion.carbsString(formatter: viewModel.carbFormatter)
        }
        return FavoriteFoodTile(food: food, detail: detail, isSelected: isSelected)
    }

    @ViewBuilder
    private func portionMenuItems(for food: StoredFavoriteFood) -> some View {
        ForEach(food.portions) { portion in
            Button(action: { viewModel.toggleFavoriteFood(food, portion: portion) }) {
                let title = FavoriteFoodSummary.portion(portion, carbFormatter: viewModel.carbFormatter)
                if viewModel.isSelected(food, portion: portion) {
                    Label(title, systemImage: "checkmark")
                }
                else {
                    Text(title)
                }
            }
        }

        if viewModel.isSelected(food) {
            Button(action: { viewModel.selectFavoriteFood(nil) }) {
                Label(String(localized: "Clear selection", comment: "Button label clearing the selected Favorite Food"), systemImage: "xmark.circle")
            }
        }
    }

    private func saveAsFavoriteFood() {
        self.showAddFavoriteFood = true
    }
    
    private func onFavoriteFoodSave(_ food: NewFavoriteFood) {
        clearExpandedRow()
        self.showAddFavoriteFood = false
        viewModel.onFavoriteFoodSave(food)
    }
}

/// A favorite food as a small square tile: the emoji large, the name under it and the carbs
/// under that. A chosen one is tinted, with a check in its corner.
struct FavoriteFoodTile: View {
    @Environment(\.carbTintColor) private var carbTintColor

    let food: StoredFavoriteFood
    let detail: String
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 2) {
            if food.foodType.isEmpty {
                Image(systemName: "fork.knife")
                    .font(.footnote)
                    .foregroundColor(carbTintColor)
                    .frame(height: 24)
            } else {
                Text(food.foodType)
                    .font(.system(size: 20))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(height: 24)
            }

            Text(food.name)
                .font(.caption.weight(.semibold))
                .foregroundColor(.primary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            HStack(spacing: 2) {
                Text(detail)
                if food.hasMultiplePortions, !isSelected {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                }
            }
            .font(.caption2)
            .foregroundColor(isSelected ? carbTintColor : .secondary)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isSelected ? carbTintColor.opacity(0.16) : Color(.tertiarySystemFill))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isSelected ? carbTintColor : .clear, lineWidth: 1.5)
        )
        .overlay(alignment: .topTrailing) {
            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundColor(carbTintColor)
                    .padding(4)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Every food and drink emoji, in groups, to choose the meal's emoji from.
struct FoodEmojiPicker: View {
    @Environment(\.dismiss) private var dismiss

    let selected: String
    let onPick: (String) -> Void

    static let groups: [(title: String, emojis: [String])] = [
        (String(localized: "Fruit and vegetables", comment: "Group of fruit and vegetable emojis in the meal emoji picker"),
         ["🍎", "🍏", "🍐", "🍊", "🍋", "🍌", "🍉", "🍇", "🍓", "🫐", "🍈", "🍒", "🍑", "🥭", "🍍", "🥥", "🥝", "🍅", "🍆", "🥑", "🥦", "🥬", "🥒", "🌶️", "🫑", "🌽", "🥕", "🫒", "🧄", "🧅", "🥔", "🍠", "🫛", "🥜", "🫘", "🌰"]),
        (String(localized: "Bread and breakfast", comment: "Group of bread and breakfast emojis in the meal emoji picker"),
         ["🍞", "🥐", "🥖", "🫓", "🥨", "🥯", "🥞", "🧇", "🥣", "🧀", "🥚", "🍳", "🧈", "🥓", "🍯"]),
        (String(localized: "Dinner", comment: "Group of dinner emojis in the meal emoji picker"),
         ["🍝", "🍕", "🍔", "🍟", "🌭", "🥪", "🌮", "🌯", "🫔", "🥙", "🧆", "🥗", "🥘", "🫕", "🍲", "🍛", "🍜", "🍚", "🍙", "🍘", "🍣", "🍱", "🥟", "🍤", "🍗", "🍖", "🥩", "🐟", "🥫"]),
        (String(localized: "Snacks and sweets", comment: "Group of snack and sweet emojis in the meal emoji picker"),
         ["🍪", "🍫", "🍬", "🍭", "🍩", "🧁", "🍰", "🎂", "🥧", "🍮", "🍦", "🍨", "🍧", "🍿", "🥠", "🍡", "🥮"]),
        (String(localized: "Drinks", comment: "Group of drink emojis in the meal emoji picker"),
         ["🥛", "🍼", "🧃", "🥤", "🧋", "☕️", "🍵", "🫖", "🧉", "💧"])
    ]

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Self.groups, id: \.title) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(group.title)
                                .font(.footnote.weight(.semibold))
                                .foregroundColor(.secondary)
                                .textCase(.uppercase)

                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 6) {
                                ForEach(group.emojis, id: \.self) { emoji in
                                    Button(action: { onPick(emoji) }) {
                                        Text(emoji)
                                            .font(.system(size: 30))
                                            .frame(maxWidth: .infinity, minHeight: 50)
                                            .background(
                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .fill(emoji == selected ? Color.accentColor.opacity(0.18) : Color.clear)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .padding()
            }
            .navigationBarTitle(String(localized: "Choose an emoji", comment: "Title of the meal emoji picker"), displayMode: .inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if !selected.isEmpty {
                        Button(action: { onPick("") }) {
                            Text("No emoji", comment: "Button in the meal emoji picker removing the emoji")
                        }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: dismiss.callAsFunction) {
                        Text("Cancel", comment: "Button label for cancel")
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// A searchable, folder-grouped list for choosing a favorite food, presented from the carb entry
/// screen. Foods saved with several amounts show those amounts only once tapped open.
struct FavoriteFoodPickerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.carbTintColor) private var carbTintColor

    let sections: [FavoriteFoodSection]
    let selectedFood: StoredFavoriteFood?
    let selectedPortionID: String?
    let carbFormatter: QuantityFormatter
    let absorptionTimeFormatter: DateComponentsFormatter
    let onSelect: (StoredFavoriteFood?, FavoriteFoodPortion?) -> Void
    /// A food or the list was changed here: the carb screen reads the favorites again.
    let onEdited: () -> Void

    @State private var searchText = ""
    /// Foods with several amounts that are tapped open. The selected one starts open.
    @State private var expandedFoodIDs: Set<String>
    /// "Edit" is on: a tap opens a food's editor instead of choosing it (Julia, 12 December 2026:
    /// "når man går inn på alle favoritter må man kunne redigere favorittlisten og enkle
    /// favoritter via der").
    @State private var isEditing = false
    @State private var editingFood: StoredFavoriteFood?
    @State private var showsWholeList = false

    init(sections: [FavoriteFoodSection], selectedFood: StoredFavoriteFood?, selectedPortionID: String?, carbFormatter: QuantityFormatter, absorptionTimeFormatter: DateComponentsFormatter, onSelect: @escaping (StoredFavoriteFood?, FavoriteFoodPortion?) -> Void, onEdited: @escaping () -> Void = {}) {
        self.sections = sections
        self.selectedFood = selectedFood
        self.selectedPortionID = selectedPortionID
        self.carbFormatter = carbFormatter
        self.absorptionTimeFormatter = absorptionTimeFormatter
        self.onSelect = onSelect
        self.onEdited = onEdited
        _expandedFoodIDs = State(initialValue: selectedFood.map { $0.hasMultiplePortions ? [$0.id] : [] } ?? [])
    }

    private var filteredSections: [FavoriteFoodSection] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return sections }
        return sections
            .map { FavoriteFoodSection(folder: $0.folder, foods: $0.foods.filter { $0.matches(searchQuery: query) }) }
            .filter { !$0.foods.isEmpty }
    }

    var body: some View {
        NavigationView {
            List {
                if isEditing {
                    Section {
                        Button(action: { showsWholeList = true }) {
                            Label(String(localized: "Folders, Order and New Foods", comment: "Button in the list of all favorites, in edit mode, opening the full favorite foods screen"), systemImage: "folder")
                        }
                    } footer: {
                        Text("Tap a food to change its name, carbs, emoji or folder.", comment: "Footer in the list of all favorites in edit mode")
                    }
                }
                else if selectedFood != nil {
                    Section {
                        Button(action: { onSelect(nil, nil) }) {
                            HStack {
                                Image(systemName: "xmark.circle")
                                Text("Clear selection", comment: "Button label clearing the selected Favorite Food")
                            }
                        }
                    }
                }

                if filteredSections.isEmpty {
                    Section {
                        Text("No matching foods", comment: "Title shown when a favorite food search returns nothing")
                            .foregroundColor(.secondary)
                    }
                }
                else {
                    ForEach(filteredSections) { section in
                        Section(header: Text(sectionTitle(for: section))) {
                            ForEach(section.foods) { food in
                                if isEditing {
                                    Button(action: { editingFood = food }) {
                                        row(for: food)
                                    }
                                }
                                else if food.hasMultiplePortions {
                                    Button(action: { toggleExpanded(food) }) {
                                        foodHeader(for: food)
                                    }
                                    .swipeActions(edge: .trailing) { editAction(food) }
                                    .contextMenu { editAction(food) }

                                    if expandedFoodIDs.contains(food.id) {
                                        ForEach(food.portions) { portion in
                                            Button(action: { onSelect(food, portion) }) {
                                                portionRow(for: portion, in: food)
                                            }
                                        }
                                    }
                                }
                                else {
                                    Button(action: { onSelect(food, nil) }) {
                                        row(for: food)
                                    }
                                    .swipeActions(edge: .trailing) { editAction(food) }
                                    .contextMenu { editAction(food) }
                                }
                            }
                        }
                    }
                }
            }
            .insetGroupedListStyle()
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .automatic), prompt: Text("Search foods", comment: "Placeholder for the favorite foods search field"))
            .navigationBarTitle(String(localized: "Favorite Foods", comment: "Title for Favorite Foods view"), displayMode: .inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(action: { withAnimation { isEditing.toggle() } }) {
                        if isEditing {
                            Text("Done", comment: "Button that ends editing the list of all favorites")
                                .fontWeight(.semibold)
                        } else {
                            Text("Edit", comment: "Button that lets the list of all favorites be edited")
                        }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: dismiss.callAsFunction) {
                        Text("Cancel", comment: "Button label for cancel")
                    }
                }
            }
            .sheet(item: $editingFood, onDismiss: onEdited) { food in
                FavoriteFoodQuickEditView(food: food)
            }
            .sheet(isPresented: $showsWholeList, onDismiss: onEdited) {
                // Its "Done" closes only itself, not the carb screen under it.
                FavoriteFoodsView()
                    .environment(\.dismissAction, { showsWholeList = false })
            }
        }
    }

    /// Opens the food's editor; on a swipe or a long press, also outside "Edit".
    private func editAction(_ food: StoredFavoriteFood) -> some View {
        Button(action: { editingFood = food }) {
            Label(String(localized: "Edit", comment: "Swipe action on a food in the list of all favorites that opens its editor"), systemImage: "pencil")
        }
        .tint(.accentColor)
    }

    private func row(for food: StoredFavoriteFood) -> some View {
        HStack(spacing: 12) {
            FavoriteFoodEmojiTile(emoji: food.foodType, tint: carbTintColor, size: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text(food.name)
                    .font(.body.weight(.semibold))
                    .foregroundColor(.primary)

                if food.hasServingSize {
                    Text(food.servingSize)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }

                Text(FavoriteFoodSummary.carbsAndAbsorption(for: food, carbFormatter: carbFormatter, absorptionTimeFormatter: absorptionTimeFormatter))
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Spacer(minLength: 8)

            if isEditing {
                Image(systemName: "pencil")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.accentColor)
            }
            else if selectedFood == food {
                Image(systemName: "checkmark")
                    .font(.footnote.weight(.bold))
                    .foregroundColor(.accentColor)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private func toggleExpanded(_ food: StoredFavoriteFood) {
        withAnimation {
            if expandedFoodIDs.contains(food.id) {
                expandedFoodIDs.remove(food.id)
            } else {
                expandedFoodIDs.insert(food.id)
            }
        }
    }

    /// Row naming a food with several amounts; tapping it shows or hides the amounts.
    private func foodHeader(for food: StoredFavoriteFood) -> some View {
        let isExpanded = expandedFoodIDs.contains(food.id)
        return HStack(spacing: 12) {
            FavoriteFoodEmojiTile(emoji: food.foodType, tint: carbTintColor, size: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text(food.name)
                    .font(.body.weight(.semibold))
                    .foregroundColor(.primary)

                Text(FavoriteFoodSummary.carbsAndAbsorption(for: food, carbFormatter: carbFormatter, absorptionTimeFormatter: absorptionTimeFormatter))
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Spacer(minLength: 8)

            if selectedFood == food, !isExpanded {
                Image(systemName: "checkmark")
                    .font(.footnote.weight(.bold))
                    .foregroundColor(.accentColor)
            }

            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundColor(Color(UIColor.tertiaryLabel))
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text(isExpanded ? "Hides the sizes" : "Shows the sizes", comment: "Accessibility hint on a favorite food with several sizes in the list of all favorites"))
    }

    private func portionRow(for portion: FavoriteFoodPortion, in food: StoredFavoriteFood) -> some View {
        HStack {
            Text(portion.hasName ? portion.name : portion.carbsString(formatter: carbFormatter))
                .foregroundColor(.primary)

            Spacer(minLength: 8)

            Text(portion.carbsString(formatter: carbFormatter))
                .foregroundColor(.secondary)

            if selectedFood == food, selectedPortionID == portion.id {
                Image(systemName: "checkmark")
                    .font(.footnote.weight(.bold))
                    .foregroundColor(.accentColor)
            }
        }
        .padding(.leading, 50)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private func sectionTitle(for section: FavoriteFoodSection) -> String {
        if let folder = section.folder {
            return folder.title
        }
        else if sections.count > 1 {
            return String(localized: "Not in a Folder", comment: "Section header for favorite foods that are not filed in a folder")
        }
        else {
            return String(localized: "All Favorites", comment: "section header for list of existing FavoriteFoods")
        }
    }
}

/// The meal's time: minus and plus move it five minutes, onto the nearest five-minute mark
/// (18:43 → 18:40 or 18:45), and tapping the time opens a wheel for any time at all.
struct MealTimeRow: View {
    @Binding var date: Date
    @Binding var isFocused: Bool

    let minimumDate: Date
    let maximumDate: Date

    static let step: TimeInterval = .minutes(5)

    /// `date` moved one step in `direction` (−1 or 1), onto the step's grid, within the limits.
    static func stepped(_ date: Date, by direction: Int, minimumDate: Date, maximumDate: Date) -> Date {
        // The minute shown, so seconds never make a step look skipped.
        let minute = (date.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60
        let target: TimeInterval
        if minute.truncatingRemainder(dividingBy: step) == 0 {
            target = minute + Double(direction) * step
        } else {
            target = (minute / step).rounded(direction > 0 ? .up : .down) * step
        }
        return min(max(Date(timeIntervalSinceReferenceDate: target), minimumDate), maximumDate)
    }

    private var canDecrement: Bool {
        Calendar.current.compare(date, to: minimumDate, toGranularity: .minute) == .orderedDescending
    }

    private var canIncrement: Bool {
        Calendar.current.compare(date, to: maximumDate, toGranularity: .minute) == .orderedAscending
    }

    private var pickerDate: Binding<Date> {
        Binding(get: { date }, set: { date = min(max($0, minimumDate), maximumDate) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Time", comment: "Title of the row choosing when a meal was eaten")
                    .foregroundColor(.primary)

                Spacer()

                Button(action: { date = Self.stepped(date, by: -1, minimumDate: minimumDate, maximumDate: maximumDate) }) {
                    Image(systemName: "minus.circle.fill")
                        .foregroundColor(.accentColor)
                        .font(.system(size: 24))
                        .opacity(canDecrement ? 1 : 0.7)
                }
                .buttonStyle(.borderless)
                .disabled(!canDecrement)
                .accessibilityLabel(Text("5 minutes earlier", comment: "Accessibility label of the button moving a meal's time 5 minutes back"))

                Text(dateString)
                    .foregroundColor(isFocused ? .accentColor : Color(UIColor.secondaryLabel))
                    .monospacedDigit()

                Button(action: { date = Self.stepped(date, by: 1, minimumDate: minimumDate, maximumDate: maximumDate) }) {
                    Image(systemName: "plus.circle.fill")
                        .foregroundColor(.accentColor)
                        .font(.system(size: 24))
                        .opacity(canIncrement ? 1 : 0.7)
                }
                .buttonStyle(.borderless)
                .disabled(!canIncrement)
                .accessibilityLabel(Text("5 minutes later", comment: "Accessibility label of the button moving a meal's time 5 minutes forward"))
            }

            if isFocused {
                DatePicker(selection: pickerDate, in: minimumDate...maximumDate, label: { EmptyView() })
                    .datePickerStyle(.wheel)
                    .labelsHidden()
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation {
                isFocused.toggle()
            }
        }
    }

    private var dateString: String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        if Calendar.current.isDateInToday(date) {
            formatter.dateStyle = .none
        } else {
            formatter.dateStyle = .short
            formatter.doesRelativeDateFormatting = true
        }
        return formatter.string(from: date)
    }
}

// MARK: - Other UI Elements
extension CarbEntryView {
    private var dismissButton: some View {
        Button(action: dismiss) {
            Text("Cancel", comment: "Button label for cancel")
        }
    }
    
    private var continueButton: some View {
        Button(action: viewModel.continueToBolus) {
            Text("Continue", comment: "Button label for continue")
        }
        .disabled(viewModel.continueButtonDisabled)
    }
    
    private var continueActionButton: some View {
        Button(action: viewModel.continueToBolus) {
            Text("Continue", comment: "Button label for continue")
        }
        .buttonStyle(ActionButtonStyle())
        .padding()
        .disabled(viewModel.continueButtonDisabled)
    }
    
}

extension CarbEntryView {
    enum Row {
        case amountConsumed, time, foodType, absorptionTime
    }
}

// MARK: - Keyboard

/// Puts a bar with "Done" above the keyboard of every text and number field on a screen, so
/// the keyboard can be put away when it is in the way — also the decimal pad, which has no
/// return key. The amount, food type and other rows here are UIKit fields from LoopKitUI,
/// which SwiftUI's keyboard toolbar does not reach, so the bar is given to each field as it
/// starts editing.
struct KeyboardDoneBar: ViewModifier {
    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { notification in
                guard let field = notification.object as? UITextField, field.inputAccessoryView == nil else { return }
                field.inputAccessoryView = KeyboardDoneBar.makeBar()
                field.reloadInputViews()
            }
            .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidBeginEditingNotification)) { notification in
                guard let view = notification.object as? UITextView, view.inputAccessoryView == nil else { return }
                view.inputAccessoryView = KeyboardDoneBar.makeBar()
                view.reloadInputViews()
            }
    }

    static func makeBar() -> UIToolbar {
        let toolbar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        let done = UIBarButtonItem(
            title: NSLocalizedString("Done", comment: "Button above the keyboard that puts the keyboard away"),
            primaryAction: UIAction { _ in KeyboardDoneBar.dismissKeyboard() }
        )
        done.style = .done
        toolbar.items = [UIBarButtonItem(systemItem: .flexibleSpace), done]
        toolbar.sizeToFit()
        return toolbar
    }

    static func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

extension View {
    /// A "Done" bar above the keyboard for every field in this view. See `KeyboardDoneBar`.
    func keyboardDoneBar() -> some View {
        modifier(KeyboardDoneBar())
    }
}

/// The meal's carbs, large and centred: the one number on the screen that matters most.
/// Tapping it opens the number pad; a favorite or an AI answer fills it in.
struct BigCarbField: View {
    @Binding var quantity: Double?
    let unit: HKUnit
    /// Owned by the screen, so it can bring the whole card above the keyboard.
    var isFocused: FocusState<Bool>.Binding
    @State private var text = ""

    private static let numberFont = Font.system(size: 52, weight: .bold, design: .rounded)

    private var unitLabel: some View {
        Text(QuantityFormatter(for: unit).localizedUnitStringWithPlurality())
            .font(.title2.weight(.semibold))
            .foregroundColor(.secondary)
    }

    private let formatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumIntegerDigits = 3
        formatter.maximumFractionDigits = 1
        return formatter
    }()

    var body: some View {
        VStack(spacing: 0) {
            // The field spans the card, so a tap anywhere near the number lands in it (a tap
            // anywhere else puts the keyboard away). The unit is drawn over it, right after
            // the number, with the number kept in the middle.
            TextField("0", text: $text)
                .keyboardType(.decimalPad)
                .focused(isFocused)
                .font(Self.numberFont)
                .multilineTextAlignment(.center)
                .monospacedDigit()
                .frame(maxWidth: .infinity)
                .overlay(
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        unitLabel.hidden()
                        Text(text.isEmpty ? "0" : text)
                            .font(Self.numberFont)
                            .monospacedDigit()
                            .hidden()
                        unitLabel
                    }
                    .allowsHitTesting(false)
                )

            Text("Carbs", comment: "Label under the large carb amount on the carb entry screen")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
        .accessibilityElement(children: .combine)
        .onChange(of: text) { newValue in
            let trimmed = String(newValue.prefix(5))
            if trimmed != newValue {
                text = trimmed
                return
            }
            let parsed = formatter.number(from: trimmed)?.doubleValue
            if parsed != quantity {
                quantity = parsed
            }
        }
        .onChange(of: quantity) { newValue in
            guard formatter.number(from: text)?.doubleValue != newValue else { return }
            text = newValue.flatMap { formatter.string(from: NSNumber(value: $0)) } ?? ""
        }
        .onAppear {
            text = quantity.flatMap { formatter.string(from: NSNumber(value: $0)) } ?? ""
        }
    }
}

/// Puts the keyboard away when the screen is tapped anywhere but a text field. Buttons and
/// rows still get their tap: the recognizer sits on the window and cancels nothing.
struct KeyboardDismissOnTapOutside: UIViewRepresentable {
    func makeUIView(context: Context) -> InstallerView { InstallerView() }
    func updateUIView(_ uiView: InstallerView, context: Context) {}

    static func dismantleUIView(_ uiView: InstallerView, coordinator: ()) {
        uiView.removeRecognizer()
    }

    final class InstallerView: UIView, UIGestureRecognizerDelegate {
        private var recognizer: UITapGestureRecognizer?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            removeRecognizer()
            guard let window else { return }
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            window.addGestureRecognizer(tap)
            recognizer = tap
        }

        func removeRecognizer() {
            if let recognizer {
                recognizer.view?.removeGestureRecognizer(recognizer)
            }
            recognizer = nil
        }

        @objc private func tapped() {
            KeyboardDoneBar.dismissKeyboard()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view {
                if current is UITextField || current is UITextView || current is UIInputView { return false }
                view = current.superview
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }
    }
}
