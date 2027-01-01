//
//  SensorIllustrations.swift
//  LibreTransmitterUI
//
//  Copyright © 2026 LoopKit Authors. All rights reserved.
//

import LibreTransmitter
import LoopKitUI
import SwiftUI

// Drawn with shapes and symbols, so they follow dark mode and stay sharp. All are hidden from VoiceOver,
// as the text beside them says the same, except the rings, which show time that passes.

// MARK: - Parts

private struct SensorDisc: View {
    var size: CGFloat
    var isActive = false

    var body: some View {
        Circle()
            .fill(Color.white) // As the sensors are, in dark mode too
            .overlay(Circle().stroke(isActive ? Color.accentColor : Color(.systemGray2), lineWidth: isActive ? 2 : 1.5))
            .overlay(Circle().fill(Color(.systemGray2)).frame(width: size * 0.14))
            .frame(width: size, height: size)
    }
}

/// Signal arcs that fade in one after another; still with Reduce Motion
private struct SignalArcs: View {
    var radii: [CGFloat]
    /// Degrees clockwise from the trailing side
    var angles: ClosedRange<Double>
    var color = Color.accentColor
    var isMoving = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isBright = false

    var body: some View {
        // Two branches, so that turning on Reduce Motion ends a running animation
        if isMoving, !reduceMotion {
            arcs { _ in
                isBright ? 0.85 : 0.2
            } animation: { index in
                .easeInOut(duration: 1.2).repeatForever(autoreverses: true).delay(Double(index) * 0.3)
            }
            .onAppear { isBright = true }
            .onDisappear { isBright = false }
        } else {
            arcs { 0.85 - 0.25 * Double($0) } animation: { _ in nil }
        }
    }

    private func arcs(opacity: @escaping (Int) -> Double, animation: @escaping (Int) -> Animation?) -> some View {
        ZStack {
            ForEach(Array(radii.enumerated()), id: \.offset) { index, radius in
                Circle()
                    .trim(from: 0, to: (angles.upperBound - angles.lowerBound) / 360)
                    .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(angles.lowerBound))
                    .frame(width: radius * 2, height: radius * 2)
                    .opacity(opacity(index))
                    .animation(animation(index), value: isBright)
            }
        }
    }
}

/// A phone whose top can be told from its bottom, with the top edge marked
private struct PhoneShape: View {
    var width: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: width * 0.2)
            .fill(Color(.secondarySystemBackground))
            .overlay(RoundedRectangle(cornerRadius: width * 0.2).stroke(Color.primary, lineWidth: 2))
            .overlay(alignment: .top) {
                Capsule().fill(Color.primary.opacity(0.8)).frame(width: width * 0.34, height: width * 0.09).padding(.top, width * 0.14)
            }
            .overlay(alignment: .top) {
                Capsule().fill(Color.accentColor).frame(width: width * 0.66, height: 4).offset(y: -2)
            }
            .overlay(alignment: .bottom) {
                Capsule().fill(Color.primary.opacity(0.45)).frame(width: width * 0.38, height: 2.5).padding(.bottom, width * 0.1)
            }
            .frame(width: width, height: width * 1.8)
    }
}

// MARK: - Scanning

/// The top edge of the phone held against the sensor on an arm. Only the signal moves: a moving phone would
/// look like something to imitate.
struct ScanIllustration: View {
    var showsProblem = false

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.guidanceColors) private var guidanceColors

    var body: some View {
        let scale: CGFloat = verticalSizeClass == .compact ? 0.66 : 1
        ZStack {
            arm
            SignalArcs(radii: [25, 33, 41], angles: 185...265, isMoving: true)
                .position(x: 112, y: 80)
            SensorDisc(size: 34)
                .position(x: 112, y: 80)
            PhoneShape(width: 42)
                .rotationEffect(.degrees(233))
                .position(x: 156, y: 47)
            if showsProblem {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(guidanceColors.warning)
                    .position(x: 24, y: 24)
            }
        }
        .frame(width: 220, height: 140)
        .scaleEffect(scale)
        .frame(width: 220 * scale, height: 140 * scale)
        // Clocks, phones and arms look the same in every language
        .environment(\.layoutDirection, .leftToRight)
        .frame(maxWidth: verticalSizeClass == .compact ? nil : .infinity)
        .accessibilityHidden(true)
    }

    /// An upper arm coming out of a sleeve, fading out where it goes on
    private var arm: some View {
        ZStack {
            Path { path in
                path.move(to: CGPoint(x: 30, y: 76))
                path.addQuadCurve(to: CGPoint(x: 220, y: 88), control: CGPoint(x: 120, y: 62))
                path.addLine(to: CGPoint(x: 220, y: 126))
                path.addQuadCurve(to: CGPoint(x: 30, y: 128), control: CGPoint(x: 120, y: 134))
                path.closeSubpath()
            }
            .fill(Color(.systemGray5))
            .overlay {
                Path { path in
                    path.move(to: CGPoint(x: 30, y: 76))
                    path.addQuadCurve(to: CGPoint(x: 220, y: 88), control: CGPoint(x: 120, y: 62))
                    path.move(to: CGPoint(x: 220, y: 126))
                    path.addQuadCurve(to: CGPoint(x: 30, y: 128), control: CGPoint(x: 120, y: 134))
                }
                .stroke(Color(.systemGray2), lineWidth: 1.5)
            }
            Path { path in
                path.move(to: CGPoint(x: 0, y: 58))
                path.addQuadCurve(to: CGPoint(x: 52, y: 64), control: CGPoint(x: 28, y: 56))
                path.addQuadCurve(to: CGPoint(x: 56, y: 137), control: CGPoint(x: 64, y: 100))
                path.addLine(to: CGPoint(x: 0, y: 140))
                path.closeSubpath()
            }
            .fill(Color(.systemGray3))
            Path { path in
                path.move(to: CGPoint(x: 45, y: 63))
                path.addQuadCurve(to: CGPoint(x: 49, y: 137), control: CGPoint(x: 57, y: 100))
            }
            .stroke(Color(.systemGray2), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
        }
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.14),
                                     .init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                             startPoint: .leading, endPoint: .trailing))
    }
}

// MARK: - Setup

/// A sensor alone, or with a transmitter on top, sending to a phone
struct ConnectionIllustration: View {
    var hasTransmitter: Bool
    var size: CGFloat = 34

    var body: some View {
        HStack(spacing: size * 0.3) {
            SensorDisc(size: size)
                .overlay {
                    if hasTransmitter {
                        RoundedRectangle(cornerRadius: size * 0.2)
                            .fill(Color(.systemGray3))
                            .overlay(RoundedRectangle(cornerRadius: size * 0.2).stroke(Color.black.opacity(0.75), lineWidth: 1.5))
                            .frame(width: size * 0.86, height: size * 0.54)
                            .overlay(alignment: .topTrailing) {
                                Image(systemName: "plus.circle.fill")
                                    .font(.system(size: size * 0.4))
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, Color.accentColor)
                                    .offset(x: size * 0.2, y: -size * 0.2)
                            }
                    }
                }
            Image(systemName: "wave.3.forward")
                .font(.system(size: size * 0.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Image(systemName: "iphone")
                .font(.system(size: size))
        }
        .accessibilityHidden(true)
    }
}

/// One of the two ways to connect, on the first setup page
struct ConnectionOptionRow: View {
    let hasTransmitter: Bool
    let text: Text

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 14))
        layout {
            ConnectionIllustration(hasTransmitter: hasTransmitter, size: 28)
                .frame(width: 104, height: 60)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
            text
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Timeline of a choice

/// Now to a while after the new sensor's warmup, one row for each sensor. Solid means connected, dashed means
/// warming up without readings, and empty means nothing.
struct ConnectTimeline: View {
    let choice: SensorConnectChoice
    let currentSensorWorks: Bool
    /// Connected, but without readings yet
    let currentSensorIsWarmingUp: Bool
    let hasCurrentSensor: Bool
    let disconnectsRunningSensor: Bool

    var body: some View {
        ConnectTimelineRows(timeline: self)
            // Here, so that it also holds for the scaled sizes in the rows
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .accessibilityHidden(true)
    }
}

private struct ConnectTimelineRows: View {
    let timeline: ConnectTimeline

    @Environment(\.guidanceColors) private var guidanceColors

    @ScaledMetric(relativeTo: .caption2) private var labelWidth: CGFloat = 54
    @ScaledMetric(relativeTo: .caption2) private var axisHeight: CGFloat = 14
    private let barHeight: CGFloat = 11
    private let warmupShare: CGFloat = 0.56

    var body: some View {
        VStack(spacing: 6) {
            if timeline.hasCurrentSensor {
                row(LocalizedString("Current", comment: "Label of the current sensor in the timeline of a choice")) { width in
                    if timeline.choice == .now, timeline.disconnectsRunningSensor {
                        ended(color: guidanceColors.critical)
                    } else if !timeline.currentSensorWorks {
                        ended(color: Color(.systemGray2))
                    } else if timeline.currentSensorIsWarmingUp {
                        warmup.frame(width: width * warmupShare)
                    } else {
                        Capsule().fill(Color(.systemGreen)).frame(width: width * warmupShare)
                    }
                }
            }
            row(LocalizedString("New", comment: "Label of the new sensor in the timeline of a choice")) { width in
                HStack(spacing: 0) {
                    warmup.frame(width: width * warmupShare)
                    if timeline.choice == .later {
                        Image(systemName: "iphone.radiowaves.left.and.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 26)
                    }
                    // Fades out, as it goes on for days
                    Capsule().fill(LinearGradient(colors: [Color(.systemGreen), Color(.systemGreen), Color(.systemGreen).opacity(0)],
                                                  startPoint: .leading, endPoint: .trailing))
                        .flipsForRightToLeftLayoutDirection(true)
                }
            }
            HStack(spacing: 0) {
                Color.clear.frame(width: labelWidth, height: 1)
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Text(LocalizedString("Now", comment: "Start of the timeline of a choice"))
                        // Centered on the end of the warmup, whatever its length in other languages
                        Text(LocalizedString("60 min", comment: "End of the new sensor's warmup in the timeline of a choice"))
                            .fixedSize()
                            .frame(width: geometry.size.width * warmupShare * 2)
                    }
                }
                .frame(height: axisHeight)
            }
            .foregroundStyle(.secondary)
        }
        .font(.caption2)
        .lineLimit(1)
        .padding(.top, 4)
    }

    private var warmup: some View {
        Capsule()
            .fill(guidanceColors.warning.opacity(0.1))
            .overlay(Capsule().strokeBorder(guidanceColors.warning, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
    }

    private func ended(color: Color) -> some View {
        HStack(spacing: 2) {
            Capsule().fill(Color(.systemGray4)).frame(width: 10)
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(color)
        }
    }

    private func row<Bars: View>(_ label: String, @ViewBuilder bars: @escaping (CGFloat) -> Bars) -> some View {
        HStack(spacing: 0) {
            Text(label)
                .foregroundStyle(.secondary)
                .minimumScaleFactor(0.7)
                // The low bars must not squeeze the label
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: labelWidth - 4, alignment: .leading)
                .padding(.trailing, 4)
            GeometryReader { geometry in
                bars(geometry.size.width)
                    .frame(width: geometry.size.width, height: barHeight, alignment: .leading)
            }
            .frame(height: barHeight)
        }
    }
}

// MARK: - Rings

private struct ProgressRing<Center: View>: View {
    let progress: Double
    let color: Color
    let size: CGFloat
    @ViewBuilder let center: Center

    var body: some View {
        ZStack {
            Circle().stroke(Color(.tertiarySystemFill), lineWidth: size * 0.08)
            // Never empty, which would look like nothing has started
            Circle()
                .trim(from: 0, to: min(max(progress, 0.03), 1))
                .stroke(color, style: StrokeStyle(lineWidth: size * 0.08, lineCap: .round))
                .rotationEffect(.degrees(-90))
            center
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(size * 0.14)
        }
        .frame(width: size, height: size)
        .padding(size * 0.04)
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// The new sensor's warmup, filling up to the time it is ready
struct WarmupRing: View {
    let startDate: Date
    /// Whether another scan is needed: blue until it is ready, so it does not look finished
    let isConnected: Bool
    let now: Date

    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var readyDate: Date { startDate.addingTimeInterval(StartedSensor.warmup) }
    private var isReady: Bool { now >= readyDate }
    /// `now` can be the start of the current minute, before a sensor that was just started
    var minutesLeft: Int { max(Int((readyDate.timeIntervalSince(max(now, startDate)) / 60).rounded(.up)), 0) }

    var body: some View {
        let isCompact = verticalSizeClass == .compact
        let size: CGFloat = isCompact ? 84 : 120
        ProgressRing(progress: now.timeIntervalSince(startDate) / StartedSensor.warmup,
                     color: isConnected || isReady ? Color(.systemGreen) : .accentColor, size: size) {
            if isReady {
                Image(systemName: isConnected ? "clock" : "checkmark")
                    .font(.system(size: size * 0.3, weight: .bold))
                    .foregroundStyle(Color(.systemGreen))
            } else {
                VStack(spacing: 0) {
                    Text(verbatim: "\(minutesLeft)")
                        .font(.system(size: size * 0.32, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text(LocalizedString("min left", comment: "Below the number of minutes in the warmup countdown"))
                        .font(.system(size: size * 0.115, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            if isConnected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: size * 0.24))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color(.systemGreen))
            }
        }
        .frame(maxWidth: isCompact ? nil : .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(format: LocalizedString("Warmup, %d minutes left", comment: "Accessibility label of the warmup countdown (1: minutes)"), minutesLeft))
        // The text beside it says what happens then
        .accessibilityHidden(isReady)
    }
}

/// The two minutes to wait before scanning a sensor again whose start could not be confirmed
struct StartWaitRing: View {
    let startDate: Date

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.guidanceColors) private var guidanceColors

    private static let doneText = LocalizedString("You can scan the sensor again now", comment: "Accessibility label at the end of the wait after a start that could not be confirmed")

    var body: some View {
        let isCompact = verticalSizeClass == .compact
        let size: CGFloat = isCompact ? 76 : 104
        let wait = SensorScanPlan.uncertainStartWait
        // Ends with the wait, so nothing keeps updating after it. The last date of a schedule is never shown.
        TimelineView(.explicit(stride(from: 0, through: wait, by: 1).map { startDate.addingTimeInterval($0) } + [.distantFuture])) { context in
            let left = max(Int((wait - context.date.timeIntervalSince(startDate)).rounded(.up)), 0)
            ProgressRing(progress: 1 - Double(left) / wait, color: left > 0 ? guidanceColors.warning : Color(.systemGreen), size: size) {
                if left > 0 {
                    Text(verbatim: String(format: "%d:%02d", left / 60, left % 60))
                        .font(.system(size: size * 0.25, weight: .bold, design: .rounded))
                        .monospacedDigit()
                } else {
                    Image(systemName: "checkmark")
                        .font(.system(size: size * 0.3, weight: .bold))
                        .foregroundStyle(Color(.systemGreen))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(left > 0
                ? String(format: LocalizedString("%d seconds until you can scan again", comment: "Accessibility label of the wait after a start that could not be confirmed (1: seconds)"), left)
                : Self.doneText)
            .onChange(of: left == 0) { _, isDone in
                if isDone {
                    UIAccessibility.post(notification: .announcement, argument: Self.doneText)
                }
            }
        }
        .frame(maxWidth: isCompact ? nil : .infinity)
    }
}

// MARK: - Two sensors

/// The sensor that was scanned is the one in use; the other one should be scanned
struct OtherSensorIllustration: View {
    @Environment(\.guidanceColors) private var guidanceColors
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        let scale: CGFloat = verticalSizeClass == .compact ? 0.75 : 1
        HStack(spacing: 16 * scale) {
            SensorDisc(size: 44 * scale)
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 20 * scale))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, guidanceColors.critical)
                        .offset(x: 6, y: -6)
                }
            Image(systemName: "arrow.forward")
                .font(.system(size: 18 * scale, weight: .semibold))
                .foregroundStyle(.secondary)
            SensorDisc(size: 44 * scale, isActive: true)
            Image(systemName: "iphone.radiowaves.left.and.right")
                .font(.system(size: 30 * scale))
                .foregroundStyle(Color.accentColor)
        }
        .feedbackIllustration()
    }
}

private extension View {
    func feedbackIllustration() -> some View {
        modifier(FeedbackIllustrationModifier())
    }
}

private struct FeedbackIllustrationModifier: ViewModifier {
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    func body(content: Content) -> some View {
        content
            .padding(.vertical, 8)
            .frame(maxWidth: verticalSizeClass == .compact ? nil : .infinity)
            .accessibilityHidden(true)
    }
}
