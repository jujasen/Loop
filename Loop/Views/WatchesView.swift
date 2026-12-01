//
//  WatchesView.swift
//  Loop
//
//  The high and low watch in one place, from the toolbar button that replaced the workout
//  presets (Julia, 28 November 2026: the presets were never used, and the high watch's card
//  took room on the home screen). What is open, what each watch is set to, what they have
//  done, and their settings.
//

import LoopKitUI
import SwiftUI

struct WatchesView: View {
    @ObservedObject private var high = EveningWatchManager.shared
    @ObservedObject private var low = LowWatchManager.shared
    @ObservedObject private var alerts = CareAlertManager.shared

    /// The bolus screen with the high watch's dose; the caller closes this screen first.
    var onReview: (EveningWatchAction) -> Void
    /// The carb screen with the low watch's grams; the caller closes this screen first.
    var onEnter: (LowWatchAction) -> Void
    var onDone: () -> Void

    var body: some View {
        NavigationView {
            List {
                if let action = low.open {
                    Section {
                        LowWatchCard(action: action, onEnter: onEnter, onDecline: { low.decline($0.id) })
                            .padding(.vertical, 6)
                    }
                }
                if let card = high.card, card.isSuggestion {
                    Section {
                        EveningWatchCard(card: card, onReview: onReview, onDecline: { high.decline($0.id) })
                            .padding(.vertical, 6)
                    }
                }

                Section {
                    statusRow(alertStatus, isOn: alerts.isEnabled)
                    NavigationLink {
                        CareAlertSettingsList()
                    } label: {
                        Text("Settings", comment: "Watch screen: link to a watch's settings")
                    }
                } header: {
                    Text(verbatim: "🔔 " + String(localized: "Alerts", comment: "Care alerts: title"))
                }

                Section {
                    statusRow(high.settings.mode == .off ? NSLocalizedString("Off", comment: "Evening watch mode") : highStatus, isOn: high.settings.mode != .off)
                    if let stop = high.state.stop, high.settings.mode == .automatic {
                        Text(EveningWatchText.stopped(stop, actions: high.state.actions))
                            .font(.footnote)
                            .foregroundColor(.orange)
                    }
                    NavigationLink {
                        EveningWatchSettingsList()
                    } label: {
                        Text("Settings", comment: "Watch screen: link to a watch's settings")
                    }
                    NavigationLink {
                        EveningWatchLogView(state: high.state)
                    } label: {
                        Text("What It Has Done", comment: "Evening watch: link to the log")
                    }
                } header: {
                    Text(verbatim: EveningWatchText.symbol + " " + EveningWatchText.name)
                }

                Section {
                    statusRow(lowStatus, isOn: low.settings.isOn)
                    NavigationLink {
                        LowWatchSettingsList()
                    } label: {
                        Text("Settings", comment: "Watch screen: link to a watch's settings")
                    }
                } header: {
                    Text(verbatim: LowWatchText.symbol + " " + LowWatchText.name)
                }

                Section {
                    if activity.isEmpty {
                        Text("Nothing in the last seven days", comment: "Watch screen: no suggestions or doses from either watch")
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(activity) { item in
                            activityRow(item)
                        }
                    }
                } header: {
                    Text("Activity", comment: "Watch screen: header above the suggestions and doses of both watches")
                } footer: {
                    Text("Suggestions and doses from both watches, newest first. Each reading the high watch looked at is under What It Has Done.", comment: "Watch screen: footer under the activity")
                }
            }
            .insetGroupedListStyle()
            .navigationTitle(Text("Watch", comment: "Title of the screen with the high and low watch, and its toolbar button"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", comment: "Done button")) { onDone() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    // MARK: - Status

    private var alertStatus: String {
        guard alerts.isEnabled else { return NSLocalizedString("Off", comment: "Evening watch mode") }
        let open = alerts.state.episodes.filter(\.isOpen)
        if let episode = open.first(where: { !$0.isAcknowledged }) ?? open.first {
            return CareAlertText.name(episode.kind) + (episode.isAcknowledged ? " ✓" : "")
        }
        let people = alerts.subscribers.count
        return String(format: String(localized: "On · reaches %d in LoopFollow", comment: "Watch screen: care alerts on (1: number of LoopFollows)"), people)
    }

    private var highStatus: String {
        let settings = high.settings
        let from = clock(settings.start)
        let to = clock(settings.end)
        switch settings.mode {
        case .off:
            return NSLocalizedString("Off", comment: "Evening watch mode")
        case .suggest:
            return settings.allDay
                ? NSLocalizedString("Suggests around the clock", comment: "Watch screen: the high watch suggests all day")
                : String(format: NSLocalizedString("Suggests %1$@–%2$@", comment: "Watch screen: the high watch suggests in the evening (1: from)(2: to)"), from, to)
        case .automatic:
            return settings.allDay
                ? String(format: NSLocalizedString("Gives itself %1$@–%2$@, suggests the rest of the day", comment: "Watch screen: the high watch doses in the evening and suggests the rest of the day (1: from)(2: to)"), from, to)
                : String(format: NSLocalizedString("Gives itself %1$@–%2$@", comment: "Watch screen: the high watch doses in the evening (1: from)(2: to)"), from, to)
        }
    }

    private var lowStatus: String {
        let settings = low.settings
        guard settings.isOn else {
            return NSLocalizedString("Off", comment: "Evening watch mode")
        }
        return settings.soundAtNight
            ? NSLocalizedString("Suggests fast carbs, with sound at night", comment: "Watch screen: the low watch is on and sounds at night")
            : NSLocalizedString("Suggests fast carbs, silent at night", comment: "Watch screen: the low watch is on and silent at night")
    }

    private func statusRow(_ text: String, isOn: Bool) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(isOn ? Color.green : Color.secondary.opacity(0.4))
                .frame(width: 8, height: 8)
            Text(text)
        }
    }

    private func clock(_ minutes: Int) -> String {
        EveningWatchText.time(Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date())
    }

    // MARK: - Activity

    private struct ActivityItem: Identifiable {
        var id: String
        var date: Date
        var title: String
        var detail: String
        var state: String
        var isWarning: Bool
    }

    /// Both watches' suggestions and doses in the last seven days, newest first.
    private var activity: [ActivityItem] {
        let since = Date().addingTimeInterval(-7 * 24 * 60 * 60)
        let highItems = high.state.actions.filter { $0.date >= since }.map { action in
            ActivityItem(
                id: "high-" + action.id,
                date: action.date,
                title: action.kind == .automatic ? EveningWatchText.doseTitle(action) : EveningWatchText.suggestionTitle(action),
                detail: EveningWatchText.reason(action),
                state: EveningWatchText.state(action),
                isWarning: action.state == .failed
            )
        }
        let lowItems = low.state.actions.filter { $0.date >= since }.map { action in
            ActivityItem(
                id: "low-" + action.id,
                date: action.date,
                title: LowWatchText.title(action),
                detail: LowWatchText.reason(action),
                state: LowWatchText.state(action),
                isWarning: false
            )
        }
        return (highItems + lowItems).sorted { $0.date > $1.date }
    }

    private func activityRow(_ item: ActivityItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.date, style: .date) + Text(verbatim: " ") + Text(item.date, style: .time)
                Spacer()
                Text(item.state)
                    .foregroundColor(item.isWarning ? .orange : .secondary)
            }
            .font(.subheadline)
            Text(item.title)
                .font(.subheadline.weight(.medium))
            Text(item.detail)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }
}
