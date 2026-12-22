import SwiftUI
import WidgetKit
#if CODEXBAR_WATCH_TESTS
@testable import CodexBarWatch
#endif

struct WatchComplicationView: View {
    let entry: WatchComplicationEntry
    let assetBundle: Bundle?

    @Environment(\.widgetFamily) private var family

    init(entry: WatchComplicationEntry, assetBundle: Bundle? = nil) {
        self.entry = entry
        self.assetBundle = assetBundle
    }

    var body: some View {
        let sample = entry.sample
        return Group {
            switch family {
            case .accessoryInline:
                WatchInlineComplication(sample: sample)
            case .accessoryCircular:
                WatchCircularComplication(sample: sample, assetBundle: assetBundle)
            case .accessoryRectangular:
                WatchRectangularComplication(sample: sample)
            case .accessoryCorner:
                WatchCornerComplication(sample: sample)
            default:
                WatchRectangularComplication(sample: sample)
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sample.accessibilityLabel)
    }
}

private struct WatchInlineComplication: View {
    let sample: WatchComplicationSample

    var body: some View {
        Label {
            Text(inlineText)
        } icon: {
            Image(systemName: statusSymbol)
        }
    }

    private var inlineText: String {
        switch sample.availability {
        case .locked:
            return "CodexBar Pro • Unlock on iPhone"
        case .empty:
            return "CodexBar • Open iPhone app"
        case .unavailable:
            return "CodexBar • Selection unavailable"
        case .value:
            let state = sample.stateLabel.map { " • \($0)" } ?? ""
            return "\(sample.providerName) \(sample.metricLabel) \(sample.exactValue)\(state)"
        }
    }

    private var statusSymbol: String {
        switch sample.availability {
        case .locked:
            return "lock.fill"
        case .empty:
            return "iphone"
        case .unavailable:
            return "questionmark.circle"
        case .value:
            if sample.isStale {
                return "clock.badge.exclamationmark"
            }
            switch sample.severity {
            case .normal:
                return "gauge.with.dots.needle.50percent"
            case .warning, .critical:
                return "exclamationmark.triangle.fill"
            }
        }
    }
}

private struct WatchComplicationProviderIcon: View {
    let badge: WatchComplicationProviderBadge
    let size: CGFloat
    let assetBundle: Bundle?

    var body: some View {
        switch badge {
        case let .asset(name):
            Image(name, bundle: assetBundle)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
        case let .symbol(name):
            Image(systemName: name)
                .font(.system(size: size * 0.85, weight: .semibold))
        }
    }
}

struct WatchCircularComplication: View {
    let sample: WatchComplicationSample
    let assetBundle: Bundle?
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.widgetRenderingMode) private var widgetRenderingMode

    init(sample: WatchComplicationSample, assetBundle: Bundle? = nil) {
        self.sample = sample
        self.assetBundle = assetBundle
    }

    var body: some View {
        if sample.availability == .locked {
            VStack(spacing: 2) {
                Image(systemName: "lock.fill")
                Text("Pro")
                    .font(.caption2.bold())
            }
        } else if sample.supportsGauge {
            Gauge(value: sample.clampedUsedFraction) {
                circularProviderLabel(iconSize: 12, staleIconSize: 9)
            } currentValueLabel: {
                Text(sample.exactValue)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.55)
                    .lineLimit(1)
            }
            .gaugeStyle(.accessoryCircular)
            .tint(resolvedGaugeTint)
            .widgetAccentable()
            .opacity(isLuminanceReduced ? 0.8 : 1)
        } else if sample.availability == .value {
            VStack(spacing: 2) {
                circularProviderLabel(iconSize: 13, staleIconSize: 10)
                Text(sample.exactValue)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.55)
                    .lineLimit(1)
            }
            .foregroundStyle(resolvedValueTint)
            .widgetAccentable()
            .opacity(isLuminanceReduced ? 0.8 : 1)
        } else {
            VStack(spacing: 1) {
                Image(systemName: sample.availability == .empty ? "iphone" : "questionmark")
                Text("--")
                    .font(.caption2.bold())
            }
        }
    }

    @ViewBuilder
    private func circularProviderLabel(iconSize: CGFloat, staleIconSize: CGFloat) -> some View {
        if sample.isStale {
            HStack(spacing: 1.5) {
                WatchComplicationProviderIcon(badge: sample.providerBadge, size: staleIconSize, assetBundle: assetBundle)
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.system(size: staleIconSize * 0.9, weight: .semibold))
            }
        } else {
            WatchComplicationProviderIcon(badge: sample.providerBadge, size: iconSize, assetBundle: assetBundle)
        }
    }

    private var resolvedGaugeTint: Color? {
        widgetRenderingMode == .fullColor ? tint : nil
    }

    private var resolvedValueTint: Color {
        widgetRenderingMode == .fullColor ? tint : .primary
    }

    private var tint: Color {
        if isLuminanceReduced {
            return .secondary
        }
        switch sample.severity {
        case .normal:
            return sample.isStale ? .secondary : .accentColor
        case .warning:
            return .orange
        case .critical:
            return .red
        }
    }
}

private struct WatchRectangularComplication: View {
    let sample: WatchComplicationSample

    var body: some View {
        if sample.availability == .locked {
            VStack(alignment: .leading, spacing: 2) {
                Label("CodexBar Pro", systemImage: "lock.fill")
                    .font(.caption.weight(.semibold))
                Text("Unlock on iPhone")
                    .font(.caption2)
            }
        } else if sample.availability == .value {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 3) {
                    Text(sample.accountContextLabel)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Text(sample.exactValue)
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .lineLimit(1)
                }
                Text(sample.metricLabel)
                    .font(.caption2)
                    .lineLimit(1)
                HStack(spacing: 3) {
                    if let stateLabel = sample.stateLabel {
                        Label(stateLabel, systemImage: statusSymbol)
                            .labelStyle(.titleAndIcon)
                    } else {
                        Text(sample.freshnessText)
                    }
                    Spacer(minLength: 2)
                    if let resetText = sample.resetText {
                        Text(resetText)
                            .lineLimit(1)
                    }
                }
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text("CodexBar")
                    .font(.caption.weight(.semibold))
                Label(
                    sample.availability == .empty ? "Open iPhone app" : "Selection unavailable",
                    systemImage: sample.availability == .empty ? "iphone" : "questionmark.circle"
                )
                .font(.caption2)
            }
        }
    }

    private var statusSymbol: String {
        sample.isStale ? "clock.badge.exclamationmark" : "exclamationmark.triangle.fill"
    }
}

private struct WatchCornerComplication: View {
    let sample: WatchComplicationSample

    @ViewBuilder
    var body: some View {
        if sample.availability == .locked {
            Image(systemName: "lock.fill")
                .widgetLabel {
                    Text("Unlock with Pro on iPhone")
                }
        } else if sample.supportsGauge {
            valueText
                .widgetLabel {
                    Gauge(value: sample.clampedUsedFraction) {
                        Text(sample.cornerContextLabel)
                    }
                    .gaugeStyle(.accessoryLinearCapacity)
                    .tint(tint)
                    .widgetAccentable()
                }
        } else {
            valueText
                .foregroundStyle(tint)
                .widgetAccentable()
                .widgetLabel {
                    Text(sample.cornerContextLabel)
                        .foregroundStyle(tint)
                        .widgetAccentable()
                }
        }
    }

    private var valueText: some View {
        Text(sample.availability == .value ? sample.exactValue : "--")
            .font(.caption.monospacedDigit().weight(.semibold))
    }

    private var tint: Color {
        if sample.availability != .value {
            return .secondary
        }
        switch sample.severity {
        case .normal:
            return sample.isStale ? .secondary : .accentColor
        case .warning:
            return .orange
        case .critical:
            return .red
        }
    }
}
