//
//  RecentReadingsView.swift
//  LibreTransmitterUI
//
//  Copyright © 2026 LoopKit Authors. All rights reserved.
//

import LibreTransmitter
import LoopKit
import LoopKitUI
import SwiftUI

/// The readings given to Loop in the last hours, newest first, as LibreLoop's recent readings
struct RecentReadingsView: View {
    @ObservedObject var recentReadings: RecentReadings
    @EnvironmentObject private var displayGlucosePreference: DisplayGlucosePreference

    var body: some View {
        List {
            Section(footer: Text(LocalizedString("Readings given to Loop in the last 3 hours, newest first. They are kept until the app closes.", comment: "Footer under the recent readings list in settings"))) {
                if recentReadings.readings.isEmpty {
                    Text(LocalizedString("No readings in the last 3 hours.", comment: "Shown in the recent readings list when there are none"))
                        .foregroundStyle(.secondary)
                }
                ForEach(recentReadings.readings) { reading in
                    NavigationLink(destination: RecentReadingDetailView(reading: reading).environmentObject(displayGlucosePreference)) {
                        row(reading)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(LocalizedString("Recent Readings", comment: "Settings row that opens the list of readings given to Loop in the last hours"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ reading: RecentReading) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(reading.date, style: .time)
                    .monospacedDigit()
                Text(RecentReadingText.source(reading.source))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(LastReadingText.glucose(reading.quantity, condition: reading.condition, trend: reading.trend,
                                         unit: displayGlucosePreference.unit))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(reading.date, style: .time))
        .accessibilityValue(LastReadingText.spokenGlucose(reading.quantity, condition: reading.condition, trend: reading.trend,
                                                          unit: displayGlucosePreference.unit) + ", " + RecentReadingText.source(reading.source))
    }
}

struct RecentReadingDetailView: View {
    var reading: RecentReading
    @EnvironmentObject private var displayGlucosePreference: DisplayGlucosePreference

    var body: some View {
        List {
            Section {
                LabeledContent(LocalizedString("Time", comment: "Row label for when a recent reading was taken"),
                               value: reading.date.formatted(date: .abbreviated, time: .standard))
                LabeledContent(LocalizedString("Glucose", comment: "Title describing glucose value"),
                               value: LastReadingText.glucose(reading.quantity, condition: reading.condition, trend: nil,
                                                              unit: displayGlucosePreference.unit))
                if let trend = reading.trend {
                    LabeledContent(LocalizedString("Trend", comment: "Row label for the trend of a recent reading"),
                                   value: trend.symbol + " " + trend.localizedDescription)
                }
                LabeledContent(LocalizedString("Source", comment: "Row label for whether a recent reading came live or as backfill"),
                               value: RecentReadingText.source(reading.source))
                if let age = reading.sensorAge {
                    LabeledContent(LocalizedString("Sensor Age", comment: "Row label for how long the sensor had been worn at a recent reading"),
                                   value: RecentReadingText.sensorAge(age))
                }
                if let smoothed = reading.smoothed {
                    LabeledContent(LocalizedString("Smoothed", comment: "Row label for whether smoothing changed a recent reading"),
                                   value: RecentReadingText.smoothed(smoothed))
                }
            } footer: {
                Text(RecentReadingText.sourceExplanation(reading.source))
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(LocalizedString("Reading", comment: "Title of the screen with the details of one recent reading"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

enum RecentReadingText {
    static func source(_ source: RecentReading.Source) -> String {
        switch source {
        case .live:
            return LocalizedString("Live", comment: "Source of a recent reading: the newest reading of a packet")
        case .backfill:
            return LocalizedString("Backfill", comment: "Source of a recent reading: filled in from the sensor's history after a gap")
        }
    }

    static func sourceExplanation(_ source: RecentReading.Source) -> String {
        switch source {
        case .live:
            return LocalizedString("The newest reading the sensor sent when it came.", comment: "Explanation of a live recent reading")
        case .backfill:
            return LocalizedString("Filled in from the sensor's history after a gap in readings.", comment: "Explanation of a backfilled recent reading")
        }
    }

    static func smoothed(_ smoothed: Bool) -> String {
        smoothed
            ? LocalizedString("Yes", comment: "Smoothing changed this recent reading")
            : LocalizedString("No", comment: "Smoothing did not change this recent reading")
    }

    static func sensorAge(_ age: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute]
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        return formatter.string(from: max(age, 0)) ?? "–"
    }
}
