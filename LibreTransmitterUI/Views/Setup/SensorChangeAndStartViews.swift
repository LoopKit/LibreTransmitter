//
//  SensorChangeAndStartViews.swift
//  LibreTransmitterUI
//
//  Copyright © 2026 LoopKit Authors. All rights reserved.
//

import LibreTransmitter
import LoopKitUI
import SwiftUI

/// Shared warning banner matching SettingsView's warning style.
struct SensorWarningBanner: View {
    enum Severity {
        case warning
        case critical
    }

    let title: String
    let message: String
    let severity: Severity

    @Environment(\.guidanceColors) private var guidanceColors

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: severity == .critical ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(severity == .critical ? guidanceColors.critical : guidanceColors.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - When to connect a new sensor

/// Whether a sensor that gets started is also connected in the same scan
enum SensorConnectChoice: CaseIterable, Identifiable {
    case now
    case later

    var id: Self { self }

    var purpose: SensorScanPurpose {
        self == .now ? .connect : .startOnly
    }

    var title: String {
        switch self {
        case .now:
            return LocalizedString("Start now, connect now", comment: "Choice on Start or Change Sensor: start the sensor and connect it in the same scan")
        case .later:
            return LocalizedString("Start now, connect manually later", comment: "Choice on Start or Change Sensor: only start the sensor, the user connects it with another scan")
        }
    }
}

struct SensorConnectAdvice: Equatable {
    /// Whether the current sensor gives readings, or will after its warm-up
    let currentSensorWorks: Bool
    let currentSensorIsWarmingUp: Bool

    /// A sensor silent for this long has probably come off or stopped; shorter gaps are often just range
    static let silentInterval: TimeInterval = 30 * 60

    init(currentSensorWorks: Bool, currentSensorIsWarmingUp: Bool = false) {
        self.currentSensorWorks = currentSensorWorks
        self.currentSensorIsWarmingUp = currentSensorIsWarmingUp
    }

    init(isPaired: Bool, sessionIsOver: Bool, status: SensorHUDStatus?, latestReading: Date?, now: Date) {
        let hasReadings = latestReading.map { status != .signalLoss || now.timeIntervalSince($0) < Self.silentInterval } ?? false
        self.init(currentSensorWorks: isPaired && !sessionIsOver && (status == .warmup || hasReadings),
                  currentSensorIsWarmingUp: status == .warmup)
    }

    /// Waiting only helps while there are readings to keep
    var recommended: SensorConnectChoice {
        currentSensorWorks ? .later : .now
    }

    var choices: [SensorConnectChoice] {
        [recommended] + SensorConnectChoice.allCases.filter { $0 != recommended }
    }

    /// True in every state the advice covers: a current sensor in warm-up has no readings to keep, a silent one may come back
    func points(for choice: SensorConnectChoice, disconnectsRunningSensor: Bool = false) -> [String] {
        switch (choice, currentSensorWorks) {
        case (.later, true):
            return [
                LocalizedString("Current sensor stays connected", comment: "Point under Start now, connect manually later"),
                LocalizedString("Warms up for up to 60 mins", comment: "Point under Start now, connect manually later"),
                LocalizedString("Scan again later to connect it", comment: "Point under Start now, connect manually later"),
                LocalizedString("Also works for a running sensor", comment: "Point under both choices on Start or Change Sensor")
            ]
        case (.now, true):
            return [
                LocalizedString("Disconnects your current sensor", comment: "Point under Start now, connect now"),
                LocalizedString("No readings for up to 60 mins", comment: "Point under Start now, connect now"),
                LocalizedString("Also works for a running sensor", comment: "Point under both choices on Start or Change Sensor")
            ]
        case (.now, false):
            let disconnects = disconnectsRunningSensor
                ? [LocalizedString("Disconnects your current sensor", comment: "Point under Start now, connect now")] : []
            return disconnects + [
                LocalizedString("For a new or running sensor", comment: "Point under Start now, connect now when there is no working sensor"),
                LocalizedString("Readings after up to 60 mins", comment: "Point under Start now, connect now when there is no working sensor"),
                LocalizedString("No second scan needed", comment: "Point under Start now, connect now when there is no working sensor")
            ]
        case (.later, false):
            return [
                LocalizedString("Warms up for up to 60 mins", comment: "Point under Start now, connect manually later"),
                LocalizedString("Does not connect until you scan again", comment: "Point under Start now, connect manually later when there is no working sensor"),
                LocalizedString("Also works for a running sensor", comment: "Point under both choices on Start or Change Sensor")
            ]
        }
    }
}

private struct SensorConnectChoiceRow: View {
    let title: String
    let points: [String]
    let timeline: ConnectTimeline
    let isRecommended: Bool
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        if isRecommended {
                            Text(LocalizedString("Recommended", comment: "Marks the recommended choice on Start or Change Sensor"))
                                .font(.caption.bold())
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    Spacer(minLength: 0)
                }
                timeline
                ForEach(points, id: \.self) { point in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: "•")
                            .accessibilityHidden(true)
                        Text(point)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(12)
            .contentShape(Rectangle())
            .overlay(RoundedRectangle(cornerRadius: 12)
                .stroke(isSelected ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: isSelected ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Start or change sensor (Libre 2 direct)

private final class PendingPairedSensor {
    var info: SensorPairingInfo?
}

private final class SensorChangeSessionHolder: ObservableObject {
    let session: SensorChangeSession
    let pending = PendingPairedSensor()

    init(
        pauseCurrentSensor: @escaping () -> Void,
        resumeCurrentSensor: @escaping () -> Void,
        finishChange: @escaping (SensorPairingInfo) -> Void
    ) {
        let pending = self.pending
        self.session = SensorChangeSession(
            pauseCurrentSensor: pauseCurrentSensor,
            resumeCurrentSensor: resumeCurrentSensor,
            finishChange: {
                if let info = pending.info {
                    finishChange(info)
                }
            }
        )
    }
}

struct SensorChangeView: View {
    private enum Phase {
        case intro
        case problem(SensorScanProblemContent)
        case result(SensorScanResultKind)
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.loopBluetoothStatus) private var bluetoothStatus

    @StateObject private var sessionHolder: SensorChangeSessionHolder
    @State private var phase: Phase = .intro
    @State private var isScanning = false
    /// Errors count only for a scan still under way; a sensor that got paired or started always counts
    @State private var awaitsOutcome = false
    @State private var isAuthenticating = false

    @State private var choice: SensorConnectChoice

    let pairingService: SensorPairingProtocol
    let currentSensorUID: () -> Data?
    /// Set when the user can choose when to connect; nil when there is only a sensor to connect
    /// Both stay as they were when the screen opened, while a scan changes what settings would pass
    @State private var advice: SensorConnectAdvice?
    /// The choices to offer after all when the sensor that was started is not used, say because it fell off
    private let otherAdvice: SensorConnectAdvice?
    @State private var hasCurrentSensor: Bool
    @State private var sessionIsOver: Bool

    init(
        advice: SensorConnectAdvice? = nil,
        otherAdvice: SensorConnectAdvice? = nil,
        hasCurrentSensor: Bool = true,
        sessionIsOver: Bool = false,
        pairingService: SensorPairingProtocol,
        currentSensorUID: @escaping () -> Data?,
        pauseCurrentSensor: @escaping () -> Void,
        resumeCurrentSensor: @escaping () -> Void,
        finishChange: @escaping (SensorPairingInfo) -> Void
    ) {
        self.pairingService = pairingService
        self.currentSensorUID = currentSensorUID
        _advice = State(initialValue: advice)
        self.otherAdvice = otherAdvice
        _hasCurrentSensor = State(initialValue: hasCurrentSensor)
        _sessionIsOver = State(initialValue: sessionIsOver)
        _choice = State(initialValue: advice?.recommended ?? .now)
        _sessionHolder = StateObject(wrappedValue: SensorChangeSessionHolder(
            pauseCurrentSensor: pauseCurrentSensor,
            resumeCurrentSensor: resumeCurrentSensor,
            finishChange: finishChange
        ))
    }

    private var title: String {
        Features.allowsStartingSensors
            ? LocalizedString("Start or Change Sensor", comment: "Settings row that opens the screen to start a new sensor or change to another one")
            : LocalizedString("Change Sensor", comment: "Navigation title of the Change Sensor screen")
    }

    /// Whether the scan costs the user a sensor that still runs. One that has ended is disconnected too,
    /// after authentication, but there is nothing to warn about.
    private var disconnectsRunningSensor: Bool {
        choice == .now && hasCurrentSensor && !sessionIsOver
    }

    private var scanButtonTitle: String {
        disconnectsRunningSensor
            ? LocalizedString("Disconnect & Scan", comment: "Destructive button title on the Change Sensor screen")
            : LocalizedString("Scan Sensor", comment: "Button title on the Connect Your Sensor onboarding screen")
    }

    private var instructions: [String] {
        if Features.allowsStartingSensors {
            return [
                disconnectsRunningSensor
                    ? LocalizedString("Confirm to disconnect your current sensor.", comment: "Step before connecting the next sensor, and the reason shown by Face ID")
                    : nil,
                LocalizedString("Hold the top of your phone still against the sensor you started.", comment: "Step to connect the next sensor")
            ].compactMap { $0 }
        }
        return [
            LocalizedString("Your current sensor will be disconnected. You get no readings until the new one connects.", comment: "Line 1 of the Change Sensor screen when starting sensors is disabled"),
            LocalizedString("Your new sensor must be activated and fully warmed up.", comment: "Line 2 of the Change Sensor screen when starting sensors is disabled"),
            LocalizedString("If another app uses this sensor, turn off Bluetooth for that app in the iPhone's Settings.", comment: "Line 3 of the Change Sensor screen when starting sensors is disabled")
        ]
    }

    /// Warning shown if a started next sensor is still warming up.
    private func warmingNextSensor(now: Date) -> StartedSensor? {
        guard Features.allowsStartingSensors,
              let started = UserDefaults.standard.startedSensor,
              started.uid != currentSensorUID(),
              !started.isOver(now: now),
              started.status == .started,
              !started.isReady(now: now) else {
            return nil
        }
        return started
    }

    private func scan(as choice: SensorConnectChoice) {
        guard !isScanning, !isAuthenticating else { return }
        guard choice == .now, hasCurrentSensor, !sessionHolder.session.isPaused else {
            startScan(purpose: choice.purpose)
            return
        }
        isAuthenticating = true
        authenticate(reason: LocalizedString("Confirm to disconnect your current sensor.", comment: "Step before connecting the next sensor, and the reason shown by Face ID")) { success in
            DispatchQueue.main.async {
                isAuthenticating = false
                guard success else { return }
                sessionHolder.session.pause()
                startScan(purpose: choice.purpose)
            }
        }
    }

    private func startScan(purpose: SensorScanPurpose) {
        pairingService.onCancel = {
            DispatchQueue.main.async {
                isScanning = false
                // Closed without an outcome: do not leave the user without readings on this screen
                if awaitsOutcome {
                    awaitsOutcome = false
                    sessionHolder.session.resumeIfNeeded()
                }
            }
        }
        isScanning = true
        awaitsOutcome = true
        do {
            try pairingService.scan(purpose: purpose)
        } catch {
            receiveError(error)
        }
    }

    private func receivePairingInfo(_ info: SensorPairingInfo) {
        awaitsOutcome = false
        isScanning = false

        guard SensorPairingStorage.savePairedSensor(info) else {
            updateReminder()
            phase = .problem(SensorScanProblemContent.make(for: PairingError.noSensorData))
            return
        }

        sessionHolder.pending.info = info
        sessionHolder.session.completeWithSavedSensor()
        phase = .result(.connected(info))
    }

    private func receiveStarted(_ started: StartedSensor) {
        awaitsOutcome = false
        isScanning = false
        NotificationHelper.scheduleStartedSensorReadyReminder(readyDate: started.readyDate)
        phase = .result(.startedForLater(started))
    }

    /// For a sensor that this scan started or confirmed before it failed. One that is not known to run gets none,
    /// and must not keep the reminder of a sensor started before it.
    private func updateReminder() {
        guard let started = UserDefaults.standard.startedSensor, started.uid != currentSensorUID() else { return }
        if started.status == .started {
            NotificationHelper.scheduleStartedSensorReadyReminder(readyDate: started.readyDate)
        } else {
            NotificationHelper.cancelStartedSensorReadyReminder()
        }
    }

    private func receiveError(_ error: Error) {
        guard awaitsOutcome || (error as? PairingError) == .startUncertain else { return }
        awaitsOutcome = false
        isScanning = false
        if SensorScanProblemContent.isUserCancellation(error) {
            sessionHolder.session.resumeIfNeeded()
            return
        }
        updateReminder()
        phase = .problem(SensorScanProblemContent.make(for: error))
    }

    private func leaveWithoutSaving() {
        sessionHolder.session.resumeIfNeeded()
        dismiss()
    }

    var body: some View {
        ZStack {
            switch phase {
            case .intro:
                introView
            case .problem(let problem):
                SensorScanProblemView(
                    problem: problem,
                    isScanning: isScanning,
                    pausedSensor: sessionHolder.session.isPaused && !sessionIsOver,
                    onRetry: { scan(as: choice) },
                    onClose: leaveWithoutSaving
                )
            case .result(let kind):
                SensorScanResultView(kind: kind) {
                    dismiss()
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(pairingService.publisher, perform: receivePairingInfo)
        .onReceive(pairingService.startedPublisher, perform: receiveStarted)
        .onReceive(pairingService.errorPublisher, perform: receiveError)
        .onDisappear {
            sessionHolder.session.resumeIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            sessionHolder.session.resumeIfNeeded()
            // Redraws a problem screen that says the sensor is paused
            sessionHolder.objectWillChange.send()
        }
    }

    private var introView: some View {
        GuidePage(content: {
            VStack(alignment: .leading, spacing: 16) {
                // Leaves room for both choices on a small phone
                if advice == nil {
                    ScanIllustration()
                        .frame(maxWidth: .infinity)
                }
                #if targetEnvironment(simulator)
                SimulatorPairingNotice(pairingService: pairingService)
                #endif
                if let bluetoothStatus {
                    SetupBluetoothWarning(status: bluetoothStatus)
                }
                if advice == nil {
                    TimelineView(.everyMinute) { context in
                        if let next = warmingNextSensor(now: context.date) {
                            SensorWarningBanner(
                                title: LocalizedString("Next sensor still warming up", comment: "Warning title on Change Sensor when a started next sensor is not ready yet"),
                                message: String(
                                    format: disconnectsRunningSensor
                                        ? LocalizedString("No readings until about %@ if you switch now.", comment: "Warning message on Change Sensor when a started next sensor is not ready yet (1: ready time)")
                                        : LocalizedString("You can connect it now. Readings start at about %@.", comment: "Message when a started next sensor is not ready yet and there is no other sensor to keep (1: ready time)"),
                                    SensorTimeFormatting.shortTime(next.readyDate)
                                ),
                                severity: .warning
                            )
                        }
                    }
                }
                if let advice {
                    Text(LocalizedString("Put the sensor on first. Connect now or later?", comment: "Question above the two choices on Start or Change Sensor"))
                        .fixedSize(horizontal: false, vertical: true)
                    CompactHeightLayout(spacing: 16) {
                        ForEach(advice.choices) { option in
                            SensorConnectChoiceRow(title: option.title, points: advice.points(for: option, disconnectsRunningSensor: hasCurrentSensor && !sessionIsOver),
                                                   timeline: ConnectTimeline(
                                                   choice: option, currentSensorWorks: advice.currentSensorWorks,
                                                   currentSensorIsWarmingUp: advice.currentSensorIsWarmingUp, hasCurrentSensor: hasCurrentSensor,
                                                   disconnectsRunningSensor: hasCurrentSensor && !sessionIsOver),
                                                   isRecommended: option == advice.recommended, isSelected: option == choice) {
                                choice = option
                            }
                            .disabled(isScanning || isAuthenticating)
                        }
                    }
                } else {
                    InstructionList(instructions: instructions)
                }
            }
            .padding(.vertical, 8)
        }) {
            CompactHeightLayout {
                Button { scan(as: choice) } label: {
                    if isScanning {
                        HStack(spacing: 10) {
                            ProgressView().tint(.white)
                            Text(LocalizedString("Scanning...", comment: "Button title while scanning a sensor"))
                        }
                        .actionButtonStyle(disconnectsRunningSensor ? .destructive : .primary)
                    } else {
                        Text(scanButtonTitle)
                            .actionButtonStyle(disconnectsRunningSensor ? .destructive : .primary)
                    }
                }
                .disabled(isScanning || isAuthenticating)

                if advice == nil, let otherAdvice {
                    Button {
                        advice = otherAdvice
                        choice = otherAdvice.recommended
                    } label: {
                        Text(LocalizedString("Start a Different Sensor", comment: "Button title when a next sensor was started, to start another one instead"))
                            .actionButtonStyle(.secondary)
                    }
                    .disabled(isScanning || isAuthenticating)
                }
            }
        }
        .navigationBarBackButtonHidden(isScanning || isAuthenticating)
    }
}
