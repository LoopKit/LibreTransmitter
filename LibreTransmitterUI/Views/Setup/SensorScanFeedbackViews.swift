//
//  SensorScanFeedbackViews.swift
//  LibreTransmitterUI
//
//  Copyright © 2026 LoopKit Authors. All rights reserved.
//

import CoreNFC
import LibreTransmitter
import LoopKitUI
import SwiftUI

/// Side by side on a phone held sideways, where a stack would leave no room between the title and the buttons
struct CompactHeightLayout<Content: View>: View {
    var alignment: HorizontalAlignment = .center
    var spacing: CGFloat = 10
    @ViewBuilder let content: Content

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = verticalSizeClass == .compact && !dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(HStackLayout(alignment: .top, spacing: spacing))
            : AnyLayout(VStackLayout(alignment: alignment, spacing: spacing))
        layout {
            content
        }
    }
}

/// The large symbol of a result or problem: centered above the text, or beside it on a phone held sideways
private struct FeedbackSymbol: View {
    let name: String
    let color: Color
    let size: CGFloat

    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        Image(systemName: name)
            .font(.system(size: size))
            .foregroundStyle(color)
            .accessibilityHidden(true)
            .frame(maxWidth: verticalSizeClass == .compact ? nil : .infinity)
            .padding(.top, 8)
    }
}

// MARK: - Result

enum SensorScanResultKind: Equatable {
    case connectedNew(startDate: Date)
    case connectedWarmingUp(startDate: Date)
    case connectedRunning
    case startedForLater(StartedSensor)

    static func connected(_ info: SensorPairingInfo) -> SensorScanResultKind {
        if let startDate = info.startDate {
            return .connectedNew(startDate: startDate)
        }
        if let startDate = info.warmupStartDate() {
            return .connectedWarmingUp(startDate: startDate)
        }
        return .connectedRunning
    }
}

struct SensorScanResultContent: Equatable {
    let title: String
    let message: String

    static func make(
        for kind: SensorScanResultKind,
        now: Date = Date(),
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> SensorScanResultContent {
        switch kind {
        case .connectedNew(let startDate), .connectedWarmingUp(let startDate):
            let readyTime = SensorTimeFormatting.shortTime(
                startDate.addingTimeInterval(StartedSensor.warmup),
                locale: locale,
                timeZone: timeZone
            )
            let wasStartedNow = if case .connectedNew = kind { true } else { false }
            return SensorScanResultContent(
                title: wasStartedNow
                    ? LocalizedString("Sensor started and connected", comment: "Result title when a new sensor was started and connected")
                    : LocalizedString("Sensor connected", comment: "Result title when an already running sensor was connected"),
                message: now >= startDate.addingTimeInterval(StartedSensor.warmup)
                    ? LocalizedString("Finishing warmup. Readings start shortly. No need to scan again.", comment: "Result body when a connected sensor's warmup takes longer than the usual hour")
                    : String(
                    format: LocalizedString("Readings start at about %@. No need to scan again.", comment: "Result body when a new sensor was started and connected (1: ready time)"),
                    readyTime
                )
            )

        case .connectedRunning:
            return SensorScanResultContent(
                title: LocalizedString("Sensor connected", comment: "Result title when an already running sensor was connected"),
                message: LocalizedString("The first reading can take up to four minutes.", comment: "Result body when an already running sensor was connected")
            )

        case .startedForLater(let started) where started.isReady(now: now):
            // Scanned again after its warmup
            return SensorScanResultContent(
                title: LocalizedString("New sensor is ready", comment: "Result title when a sensor started earlier has warmed up"),
                message: LocalizedString("Tap Start or Change Sensor to connect it.", comment: "Result body when a sensor started earlier has warmed up")
            )

        case .startedForLater(let started):
            let readyTime = SensorTimeFormatting.shortTime(
                started.readyDate,
                locale: locale,
                timeZone: timeZone
            )
            return SensorScanResultContent(
                title: LocalizedString("New sensor started", comment: "Result title when a new sensor was started for later"),
                message: String(
                    format: LocalizedString("Ready at about %@. Then tap Start or Change Sensor to connect it.", comment: "Result body when a new sensor was started for later (1: ready time)"),
                    readyTime
                )
            )
        }
    }
}

struct SensorScanResultView: View {
    let kind: SensorScanResultKind
    let onDone: () -> Void

    @Environment(\.loopBluetoothStatus) private var bluetoothStatus
    @State private var notificationsAreOff = false
    @ScaledMetric(relativeTo: .largeTitle) private var iconSize: CGFloat = 52

    private func reminderText(now: Date) -> String? {
        guard case .startedForLater(let started) = kind, !started.isReady(now: now) else {
            return nil
        }
        return notificationsAreOff
            ? LocalizedString("Notifications are off, so you will not get a reminder.", comment: "Shown after starting a sensor for later when notifications are off")
            : LocalizedString("You will get a reminder.", comment: "Shown after starting a sensor for later")
    }

    /// The start of a warmup to count down, if there is one
    private var warmupStart: Date? {
        switch kind {
        case .connectedNew(let startDate), .connectedWarmingUp(let startDate):
            return startDate
        case .startedForLater(let started):
            return started.startDate
        case .connectedRunning:
            return nil
        }
    }

    private var isConnected: Bool {
        if case .startedForLater = kind { return false }
        return true
    }

    var body: some View {
        GuidePage(content: {
            TimelineView(.everyMinute) { context in
                let content = SensorScanResultContent.make(for: kind, now: context.date)
                VStack(alignment: .leading, spacing: 16) {
                    CompactHeightLayout(alignment: .leading, spacing: 16) {
                        if let warmupStart {
                            WarmupRing(startDate: warmupStart, isConnected: isConnected, now: context.date)
                        } else {
                            FeedbackSymbol(name: "checkmark.circle.fill", color: Color(.systemGreen), size: iconSize)
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text(content.title)
                                .font(.title2.bold())
                                .fixedSize(horizontal: false, vertical: true)
                            Text(content.message)
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if let reminderText = reminderText(now: context.date) {
                                Label(reminderText, systemImage: notificationsAreOff ? "bell.slash.fill" : "bell.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(notificationsAreOff ? .primary : .secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if let bluetoothStatus {
                        SetupBluetoothWarning(status: bluetoothStatus)
                    }
                }
            }
            .padding(.vertical, 8)
        }) {
            CompactHeightLayout {
                Button(action: onDone) {
                    Text(LocalizedString("Done", comment: "Button title to finish sensor scan result"))
                        .actionButtonStyle(.primary)
                }
            }
        }
        .navigationBarBackButtonHidden(true)
        .task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            notificationsAreOff = settings.authorizationStatus == .notDetermined || NotificationPermissionStatus(settings).problem == .notificationsOff
        }
    }
}

// MARK: - Problem

struct SensorScanProblemContent: Equatable {
    enum PrimaryAction: Equatable {
        case retry(String)
        case done(String)

        var title: String {
            switch self {
            case .retry(let title), .done(let title):
                return title
            }
        }

        var isDone: Bool {
            if case .done = self { return true }
            return false
        }
    }

    enum Visual: Equatable {
        case holdPhone
        case wait
        case otherSensor
        case symbol(String, isCritical: Bool)
    }

    let title: String
    let message: String
    let primaryAction: PrimaryAction
    let visual: Visual

    static func isUserCancellation(_ error: Error) -> Bool {
        if let nfcError = error as? NFCReaderError,
           nfcError.code == .readerSessionInvalidationErrorUserCanceled {
            return true
        }
        return false
    }

    static func make(for error: Error) -> SensorScanProblemContent {
        let scanAgain = LocalizedString("Scan Again", comment: "Button title to scan a sensor again after a problem")
        let tryAgain = LocalizedString("Try Again", comment: "Button title to try scanning a sensor again")
        let done = LocalizedString("Done", comment: "Button title to close the sensor scan problem screen")

        guard let pairingError = error as? PairingError else {
            return genericReadProblem(buttonTitle: tryAgain)
        }

        switch pairingError {
        case .startUncertain:
            return SensorScanProblemContent(
                title: LocalizedString("Not sure it started", comment: "Problem title when contact was lost while starting a sensor"),
                message: LocalizedString("Could not confirm that the sensor started. Wait two minutes from your first scan, then scan the same sensor again. It will not be started twice.", comment: "Problem body when contact was lost while starting a sensor"),
                primaryAction: .retry(scanAgain),
                visual: .wait
            )

        case .currentSensorScanned:
            return SensorScanProblemContent(
                title: LocalizedString("This is your current sensor", comment: "Problem title when the user scanned their current sensor instead of the new one"),
                message: LocalizedString("Scan the new one instead. To connect this one again, tap Cancel, open Start or Change Sensor and choose “Start now, connect now”.", comment: "Problem body when the user scanned their current sensor instead of the new one"),
                primaryAction: .retry(scanAgain),
                visual: .otherSensor
            )

        case .sensorEnded:
            return SensorScanProblemContent(
                title: LocalizedString("This sensor has ended", comment: "Problem title when a scanned sensor has already ended"),
                message: LocalizedString("It cannot be started again. Use a new sensor.", comment: "Problem body when a scanned sensor has already ended"),
                primaryAction: .retry(scanAgain),
                visual: .symbol("clock.badge.xmark", isCritical: true)
            )

        case .startingNotAllowed:
            return SensorScanProblemContent(
                title: LocalizedString("Sensor Not Started", comment: "Settings warning title when the sensor has not been started yet"),
                message: LocalizedString("This sensor hasn't been started. Start it with the Libre app or reader.", comment: "Settings warning text when the sensor has not been started yet"),
                primaryAction: .retry(scanAgain),
                visual: .symbol("exclamationmark.triangle.fill", isCritical: false)
            )

        case .wrongSensorType(let patchInfo):
            return SensorScanProblemContent(
                title: LocalizedString("Sensor not supported", comment: "Problem title when the scanned sensor cannot be used"),
                message: String(format: LocalizedString("Only Libre 2 sensors can connect directly. (Code: %@)", comment: "Problem body when the scanned sensor is not a Libre 2 (1: the sensor's patch info, for a report)"),
                                patchInfo.hexEncodedString().uppercased()),
                primaryAction: .retry(scanAgain),
                visual: .symbol("nosign", isCritical: true)
            )

        case .nfcNotSupported:
            return SensorScanProblemContent(
                title: LocalizedString("Scanning not available", comment: "Problem title when the phone has no NFC"),
                message: LocalizedString("This phone cannot scan Libre 2 sensors.", comment: "Problem body when the phone has no NFC"),
                primaryAction: .done(done),
                visual: .symbol("iphone.slash", isCritical: true)
            )

        case .gen2CredentialsUnavailable:
            return SensorScanProblemContent(
                title: LocalizedString("Sensor not supported", comment: "Problem title when the scanned sensor cannot be used"),
                message: LocalizedString("This version of the Libre 2 is not supported yet.", comment: "Problem body when the scanned Libre 2 uses unknown keys"),
                primaryAction: .done(done),
                visual: .symbol("nosign", isCritical: true)
            )

        case .gen2KeysUnavailable:
            return SensorScanProblemContent(
                title: LocalizedString("Internet connection needed", comment: "Problem title when sensor keys could not be downloaded"),
                message: LocalizedString("Connect to Wi-Fi or cellular data and try again. Nothing was changed on the sensor.", comment: "Problem body when sensor keys could not be downloaded"),
                primaryAction: .retry(tryAgain),
                visual: .symbol("wifi.exclamationmark", isCritical: false)
            )

        case .gen2KeysRejected:
            return SensorScanProblemContent(
                title: LocalizedString("Could not check sensor keys", comment: "Problem title when downloaded sensor keys failed verification"),
                message: LocalizedString("Try again on a different network.", comment: "Problem body when downloaded sensor keys failed verification"),
                primaryAction: .retry(tryAgain),
                visual: .symbol("wifi.exclamationmark", isCritical: false)
            )

        case .readInterrupted, .streamingNotEnabled, .noSensorData, .noTagInfo, .noPatchInfo, .decryptionError:
            return genericReadProblem(buttonTitle: tryAgain)
        }
    }

    private static func genericReadProblem(buttonTitle: String) -> SensorScanProblemContent {
        SensorScanProblemContent(
            title: LocalizedString("Could not read the sensor", comment: "Problem title when a sensor scan could not be completed"),
            message: LocalizedString("Hold the top of your phone still against the sensor and try again.", comment: "Problem body when a sensor scan could not be completed"),
            primaryAction: .retry(buttonTitle),
            visual: .holdPhone
        )
    }
}

struct SensorScanProblemView: View {
    @State private var shownAt = Date()
    let problem: SensorScanProblemContent
    let isScanning: Bool
    /// The current sensor is disconnected until this screen is left
    var pausedSensor = false
    let onRetry: () -> Void
    let onClose: () -> Void

    @Environment(\.guidanceColors) private var guidanceColors
    @ScaledMetric(relativeTo: .largeTitle) private var iconSize: CGFloat = 48

    private var pausedCallout: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "pause.circle.fill")
                .foregroundStyle(guidanceColors.warning)
                .accessibilityHidden(true)
            Text(problem.primaryAction.isDone
                ? LocalizedString("Your current sensor is paused. Tap Done to reconnect it.", comment: "Shown on a scan problem while the current sensor is disconnected, with a Done button")
                : LocalizedString("Your current sensor is paused. Tap Cancel to reconnect it.", comment: "Shown on a scan problem while the current sensor is disconnected, with a Cancel button"))
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline.weight(.medium))
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(guidanceColors.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(guidanceColors.warning.opacity(0.45)))
        .padding(.top, 4)
    }

    @ViewBuilder
    private var visual: some View {
        switch problem.visual {
        case .holdPhone:
            ScanIllustration(showsProblem: true)
        case .wait:
            // The sensor that was started, from when the command was sent
            StartWaitRing(startDate: UserDefaults.standard.startedSensor?.startDate ?? shownAt)
        case .otherSensor:
            OtherSensorIllustration()
        case .symbol(let name, let isCritical):
            FeedbackSymbol(name: name, color: isCritical ? guidanceColors.critical : guidanceColors.warning, size: iconSize)
        }
    }

    var body: some View {
        GuidePage(content: {
            CompactHeightLayout(alignment: .leading, spacing: 16) {
                visual

                VStack(alignment: .leading, spacing: 8) {
                    Text(problem.title)
                        .font(.title2.bold())
                        .fixedSize(horizontal: false, vertical: true)
                    Text(problem.message)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if pausedSensor {
                        pausedCallout
                    }
                }
                .accessibilityElement(children: .combine)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
        }) {
            CompactHeightLayout {
                switch problem.primaryAction {
                case .retry(let title):
                    Button(action: onRetry) {
                        if isScanning {
                            HStack(spacing: 10) {
                                ProgressView().tint(.white)
                                Text(LocalizedString("Scanning...", comment: "Button title while scanning a sensor"))
                            }
                            .actionButtonStyle(.primary)
                        } else {
                            Text(title)
                                .actionButtonStyle(.primary)
                        }
                    }
                    .disabled(isScanning)

                    Button(action: onClose) {
                        Text(LocalizedString("Cancel", comment: "Cancel button"))
                            .actionButtonStyle(.secondary)
                    }
                    .disabled(isScanning)

                case .done(let title):
                    Button(action: onClose) {
                        Text(title)
                            .actionButtonStyle(.primary)
                    }
                }
            }
        }
        .navigationBarBackButtonHidden(isScanning)
    }
}
