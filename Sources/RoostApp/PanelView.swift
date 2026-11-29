import AppKit
import RoostAppModel
import RoostCore
import RoostIPC
import SwiftUI

enum PanelMetrics {
    static let width: CGFloat = 320
    static let padding: CGFloat = 16
    static let sectionSpacing: CGFloat = 12
    static let chipSpacing: CGFloat = 6
    static let labelColumn: CGFloat = 64
}

/// Pure popover panel over a `PanelPresentation`. Action closures emit model
/// `AppUserAction`s; the view never talks to the socket or notifications.
public struct PanelView: View {
    public var presentation: PanelPresentation
    public var customDurationText: String
    public var recentSessions: [SessionLogEntry]
    public var usesSolidBackground: Bool
    public var symbolBounceToken: Int
    public var onAction: (AppUserAction) -> Void
    public var onOpenConfig: () -> Void
    public var onAbout: () -> Void
    public var onQuit: () -> Void

    public init(
        presentation: PanelPresentation, customDurationText: String = "",
        recentSessions: [SessionLogEntry] = [], usesSolidBackground: Bool = false,
        symbolBounceToken: Int = 0, onAction: @escaping (AppUserAction) -> Void = { _ in },
        onOpenConfig: @escaping () -> Void = {}, onAbout: @escaping () -> Void = {},
        onQuit: @escaping () -> Void = {}
    ) {
        self.presentation = presentation
        self.customDurationText = customDurationText
        self.recentSessions = recentSessions
        self.usesSolidBackground = usesSolidBackground
        self.symbolBounceToken = symbolBounceToken
        self.onAction = onAction
        self.onOpenConfig = onOpenConfig
        self.onAbout = onAbout
        self.onQuit = onQuit
    }

    public var body: some View {
        panelBody
            .padding(PanelMetrics.padding)
            .frame(width: PanelMetrics.width, alignment: .topLeading)
            .background { panelBackground }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(presentation.voiceOverLabel)
    }

    @ViewBuilder private var panelBody: some View {
        switch presentation.kind {
        case .off:
            OffPanel(
                presentation: presentation, customDurationText: customDurationText,
                isGallery: usesSolidBackground, onAction: onAction, header: header)
        case .customEntry:
            CustomEntryPanel(
                presentation: presentation, customDurationText: customDurationText,
                isGallery: usesSolidBackground, onAction: onAction, header: header)
        case .belowFloor:
            BelowFloorPanel(
                presentation: presentation, customDurationText: customDurationText,
                isGallery: usesSolidBackground, onAction: onAction, header: header)
        case .notInstalled:
            NotInstalledPanel(presentation: presentation, header: header)
        case .on:
            ActivePanel(
                presentation: presentation, endingSoon: false, isGallery: usesSolidBackground,
                onAction: onAction, header: header)
        case .endingSoon:
            ActivePanel(
                presentation: presentation, endingSoon: true, isGallery: usesSolidBackground,
                onAction: onAction, header: header)
        case .problem:
            ProblemPanel(presentation: presentation, header: header)
        case .firstRun:
            FirstRunPanel(
                presentation: presentation, customDurationText: customDurationText,
                isGallery: usesSolidBackground, onAction: onAction, header: header)
        }
    }

    private var header: some View {
        PanelHeader(
            title: chromeTitle, tint: headerTint,
            symbol: presentation.kind == .on || presentation.kind == .endingSoon
                ? "bird.fill" : "bird",
            bounceToken: symbolBounceToken, more: moreMenu,
            voiceOver: presentation.voiceOverLabel)
    }

    private var chromeTitle: String {
        switch presentation.kind {
        case .off, .customEntry, .belowFloor, .firstRun:
            Copy.App.title
        default:
            presentation.title
        }
    }

    private var headerTint: Color? {
        switch presentation.kind {
        case .on: Color.green
        case .endingSoon: Color.orange
        default: nil
        }
    }

    @ViewBuilder private var moreMenu: some View {
        if usesSolidBackground {
            MoreGlyph()
        } else {
            Menu {
                Menu(Copy.App.recentSessions) {
                    Button(Copy.App.recentSessions) { onAction(.fetchRecentSessions) }
                    Divider()
                    if recentSessions.isEmpty {
                        Text(Copy.App.noRecentSessions)
                    } else {
                        ForEach(Array(recentSessions.enumerated()), id: \.offset) { _, entry in
                            Text(Self.recentSessionSummary(entry))
                        }
                    }
                }
                Button(Copy.App.openConfig, action: onOpenConfig)
                Button(Copy.App.about, action: onAbout)
                if presentation.quitVisible {
                    Divider()
                    Button(Copy.App.quit, action: onQuit)
                }
            } label: {
                MoreGlyph()
            }
            .menuStyle(.borderlessButton)
            .accessibilityLabel(Copy.App.more)
        }
    }

    private static func recentSessionSummary(_ entry: SessionLogEntry) -> String {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.timeZone = .current
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let start =
            ISO8601DateFormatter().date(from: entry.startedAt).map(formatter.string)
            ?? entry.startedAt
        return "\(start) · \(entry.reason)"
    }

    @ViewBuilder private var panelBackground: some View {
        if usesSolidBackground {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
        } else {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.regularMaterial)
        }
    }
}

struct OffPanel<Header: View>: View {
    var presentation: PanelPresentation
    var customDurationText: String
    var isGallery: Bool
    var onAction: (AppUserAction) -> Void
    var header: Header

    var body: some View {
        VStack(alignment: .leading, spacing: PanelMetrics.sectionSpacing) {
            header
            if let subtitle = presentation.subtitle {
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            OffStateControls(
                presentation: presentation, customDurationText: customDurationText,
                isGallery: isGallery, onAction: onAction)
        }
    }
}

struct CustomEntryPanel<Header: View>: View {
    var presentation: PanelPresentation
    var customDurationText: String
    var isGallery: Bool
    var onAction: (AppUserAction) -> Void
    var header: Header

    var body: some View {
        OffPanel(
            presentation: presentation, customDurationText: customDurationText,
            isGallery: isGallery,
            onAction: onAction, header: header)
    }
}

struct BelowFloorPanel<Header: View>: View {
    var presentation: PanelPresentation
    var customDurationText: String
    var isGallery: Bool
    var onAction: (AppUserAction) -> Void
    var header: Header

    var body: some View {
        OffPanel(
            presentation: presentation, customDurationText: customDurationText,
            isGallery: isGallery,
            onAction: onAction, header: header)
    }
}

struct NotInstalledPanel<Header: View>: View {
    var presentation: PanelPresentation
    var header: Header

    var body: some View {
        VStack(alignment: .leading, spacing: PanelMetrics.sectionSpacing) {
            header
            if let subtitle = presentation.subtitle {
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let command = presentation.installCommand {
                InstallCommandView(command: command)
            }
            ForEach(presentation.footer, id: \.self) { line in
                if line != presentation.installCommand {
                    Text(line)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct ProblemPanel<Header: View>: View {
    var presentation: PanelPresentation
    var header: Header

    var body: some View {
        NotInstalledPanel(presentation: presentation, header: header)
    }
}

struct FirstRunPanel<Header: View>: View {
    var presentation: PanelPresentation
    var customDurationText: String
    var isGallery: Bool
    var onAction: (AppUserAction) -> Void
    var header: Header

    var body: some View {
        VStack(alignment: .leading, spacing: PanelMetrics.sectionSpacing) {
            header
            VStack(alignment: .leading, spacing: 8) {
                Text(presentation.title)
                    .font(.body.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle = presentation.subtitle {
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let allow = presentation.allowNotificationsButton {
                    Button(allow) { onAction(.requestAuthorization) }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                }
                Button(Copy.App.dismissFirstRun) { onAction(.dismissFirstRun) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
            OffStateControls(
                presentation: presentation, customDurationText: customDurationText,
                isGallery: isGallery, onAction: onAction)
        }
    }
}

struct ActivePanel<Header: View>: View {
    var presentation: PanelPresentation
    var endingSoon: Bool
    var isGallery: Bool
    var onAction: (AppUserAction) -> Void
    var header: Header

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let countdown = presentation.countdown {
                Text(countdown)
                    .font(.system(.title, design: .default).monospacedDigit().weight(.medium))
                    .foregroundStyle(endingSoon ? Color.orange : Color.primary)
                    .accessibilityLabel(countdown)
            }
            if let leftUntil = presentation.leftUntil {
                Text(leftUntil)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let progress = presentation.progress {
                ProgressBar(progress: progress, tint: endingSoon ? .orange : .accentColor)
            }
            VStack(alignment: .leading, spacing: 4) {
                if let battery = presentation.batteryLine {
                    DetailRow(label: Copy.App.batteryLabel, value: battery)
                    if let projection = presentation.projectionLine {
                        DetailRow(label: "", value: projection, secondary: true)
                    }
                }
                if let power = presentation.powerLine {
                    DetailRow(label: Copy.App.powerLabel, value: power)
                }
                if let heat = presentation.heatLine {
                    DetailRow(label: Copy.App.heatLabel, value: heat)
                }
                if let ssh = presentation.sshLine {
                    DetailRow(label: Copy.App.sshLabel, value: ssh)
                }
            }
            .padding(.top, 2)
            HStack(spacing: 8) {
                Button(Copy.App.extendThirty) { onAction(.extend(30 * 60)) }
                    .buttonStyle(.bordered)
                Button(Copy.App.extendSixty) { onAction(.extend(60 * 60)) }
                    .buttonStyle(.bordered)
                Spacer(minLength: 8)
                StopMenuButton(
                    items: presentation.stopMenuItems, isGallery: isGallery, onAction: onAction)
            }
            .controlSize(.regular)
            .padding(.top, 4)
            if let last = presentation.lastSessionLine {
                Divider().padding(.top, 4)
                Text("\(Copy.App.lastLabel): \(last)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct OffStateControls: View {
    var presentation: PanelPresentation
    var customDurationText: String
    var isGallery: Bool
    var onAction: (AppUserAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Copy.App.durationSection)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .tracking(0.4)
            ChipCloud(chips: presentation.durationChips) { index in
                if AppDurationChoice.allCases.indices.contains(index) {
                    onAction(.selectDuration(AppDurationChoice.allCases[index]))
                }
            }
            if showsCustomField {
                CustomDurationField(
                    text: customDurationText, preview: presentation.customPreview,
                    error: presentation.customError, isGallery: isGallery,
                    onChange: { onAction(.customDurationChanged($0)) },
                    onSubmit: { onAction(.start) })
            }
            Text(Copy.App.floorSection)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .tracking(0.4)
                .padding(.top, 4)
            ChipCloud(chips: presentation.floorChips) { index in
                let floors = [10, 20, 30, 50]
                if floors.indices.contains(index) {
                    onAction(.selectFloor(floors[index]))
                }
            }
            if let title = presentation.primaryButton {
                Button {
                    onAction(.start)
                } label: {
                    Text(title)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!presentation.primaryEnabled)
                .padding(.top, 6)
            }
            ForEach(Array(presentation.footer.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.callout)
                    .foregroundStyle(presentation.primaryEnabled ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var showsCustomField: Bool {
        presentation.kind == .customEntry
            || presentation.durationChips.contains { $0.selected && $0.title == Copy.App.custom }
    }
}

struct PanelHeader<More: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var title: String
    var tint: Color?
    var symbol: String
    var bounceToken: Int
    var more: More
    var voiceOver: String

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: symbol)
                .symbolEffect(.bounce, value: reduceMotion ? 0 : bounceToken)
                .accessibilityHidden(true)
            if let tint {
                Circle()
                    .fill(tint)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            more
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(voiceOver)
    }
}

struct ChipCloud: View {
    var chips: [ChipPresentation]
    var onSelect: (Int) -> Void

    var body: some View {
        FlexibleChipRow(chips: chips, onSelect: onSelect)
    }
}

struct FlexibleChipRow: View {
    var chips: [ChipPresentation]
    var onSelect: (Int) -> Void

    var body: some View {
        WrappingHStack(spacing: PanelMetrics.chipSpacing) {
            ForEach(Array(chips.enumerated()), id: \.offset) { index, chip in
                ChipButton(chip: chip) { onSelect(index) }
            }
        }
    }
}

struct ChipButton: View {
    var chip: ChipPresentation
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(chip.title)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(chip.selected ? Color.accentColor : Color.primary.opacity(0.08))
                .foregroundStyle(chip.selected ? Color.white : Color.primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(chip.disabled)
        .opacity(chip.disabled ? 0.4 : 1)
        .accessibilityAddTraits(chip.selected ? .isSelected : [])
        .accessibilityLabel(chip.title)
    }
}

struct CustomDurationField: View {
    var text: String
    var preview: String?
    var error: String?
    var isGallery: Bool
    var onChange: (String) -> Void
    var onSubmit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isGallery {
                galleryField
            } else {
                TextField(
                    Copy.App.customPlaceholder,
                    text: Binding(get: { text }, set: onChange)
                )
                .textFieldStyle(.roundedBorder)
                .font(.body.monospacedDigit())
                .onSubmit(onSubmit)
                .accessibilityLabel(Copy.App.custom)
            }
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(Color.red)
            } else if let preview {
                Text(preview)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var galleryField: some View {
        Text(text.isEmpty ? Copy.App.customPlaceholder : text)
            .font(.body.monospacedDigit())
            .foregroundStyle(text.isEmpty ? .secondary : .primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
            )
            .accessibilityLabel(Copy.App.custom)
    }
}

struct InstallCommandView: View {
    var command: String

    var body: some View {
        Text(command)
            .font(.system(.body, design: .monospaced))
            .textSelection(.enabled)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityLabel(command)
    }
}

struct DetailRow: View {
    var label: String
    var value: String
    var secondary: Bool = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: PanelMetrics.labelColumn, alignment: .leading)
            Text(value)
                .font(.callout.monospacedDigit())
                .foregroundStyle(secondary ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct ProgressBar: View {
    var progress: Double
    var tint: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule()
                    .fill(tint)
                    .frame(width: max(4, geo.size.width * min(max(progress, 0), 1)))
            }
        }
        .frame(height: 8)
        .accessibilityValue("\(Int((progress * 100).rounded()))%")
    }
}

struct MoreGlyph: View {
    var body: some View {
        Text("⋯")
            .font(.title2.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(width: 28, height: 24)
            .contentShape(Rectangle())
            .accessibilityLabel(Copy.App.more)
    }
}

struct StopMenuButton: View {
    var items: [String]
    var isGallery: Bool
    var onAction: (AppUserAction) -> Void

    var body: some View {
        if isGallery {
            stopLabel
        } else {
            Menu {
                ForEach(items, id: \.self) { item in
                    Button(item) {
                        if item == Copy.App.stopAndSleep {
                            onAction(.stopAndSleep)
                        } else {
                            onAction(.stop)
                        }
                    }
                }
            } label: {
                Text(Copy.App.stopMenu)
            }
            .menuStyle(.borderlessButton)
            .buttonStyle(.bordered)
            .tint(.primary)
            .accessibilityLabel(Copy.App.stop)
        }
    }

    private var stopLabel: some View {
        Text(Copy.App.stopMenu)
            .font(.body.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
            .accessibilityLabel(Copy.App.stop)
    }
}

/// Simple wrapping horizontal layout for chips. Avoids third-party layout deps.
struct WrappingHStack<Content: View>: View {
    var spacing: CGFloat
    @ViewBuilder var content: () -> Content

    var body: some View {
        WrappingLayout(spacing: spacing) {
            content()
        }
    }
}

private struct WrappingLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = arrange(proposal: proposal, subviews: subviews)
        let width = proposal.width ?? frames.map(\.maxX).max() ?? 0
        let height = frames.map(\.maxY).max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        let frames = arrange(
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height),
            subviews: subviews)
        for (index, subview) in subviews.enumerated() {
            guard index < frames.count else { continue }
            let slot = frames[index]
            subview.place(
                at: CGPoint(x: bounds.minX + slot.minX, y: bounds.minY + slot.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(slot.size))
        }
    }

    private func arrange(proposal: ProposedViewSize, subviews: Subviews) -> [CGRect] {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var frames: [CGRect] = []
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth, x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return frames
    }
}
