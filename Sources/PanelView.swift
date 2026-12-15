import SwiftUI

/// Live app state shared by the controller, the menu bar panel and the icon.
@MainActor
final class AppState: ObservableObject {
    @Published var configured = false
    @Published var resolveRunning = false
    @Published var isBackingUp = false
    @Published var phase: BackupPhase?
    @Published var pendingFireDate: Date?
    @Published var pendingDuration: TimeInterval = 30
    @Published var pendingAfterResolve = false
    @Published var lastError: String?
    @Published var lastMessage: String?
    @Published var lastBackupAt: Date?
}

struct PanelActions {
    let backUpNow: () -> Void
    let startNow: () -> Void
    let setAutomatic: (Bool) -> Void
    let restore: () -> Void
    let openFolder: () -> Void
    let settings: () -> Void
    let log: () -> Void
    let quit: () -> Void
}

// MARK: - The panel

struct PanelView: View {
    @ObservedObject var state: AppState
    @ObservedObject var settings: AppSettings
    let actions: PanelActions

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            statusCard
            if showPrimaryButton {
                Button(action: actions.backUpNow) {
                    Label(state.resolveRunning ? "Quit Resolve to back up" : "Back Up Now",
                          systemImage: "square.on.square")
                }
                .buttonStyle(PanelButtonStyle(kind: .primary))
                .disabled(state.resolveRunning)
            }
            switches
            footerButtons
            HStack {
                Text("v1.1.1")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.3))
                Spacer()
                Button("Quit Salai", action: actions.quit)
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.45))
            }
        }
        .padding(16)
        .frame(width: BubbleMetrics.width)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var showPrimaryButton: Bool {
        state.configured && !state.isBackingUp && state.pendingFireDate == nil
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 11) {
            SquaresLogo(size: 28, animating: state.isBackingUp)
            VStack(alignment: .leading, spacing: 1) {
                Text("Salai").font(.system(size: 17, weight: .semibold))
                Text("DaVinci Resolve library backup")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.5))
            }
            Spacer()
        }
    }

    // MARK: Status card

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            statusContent
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Card())
    }

    @ViewBuilder
    private var statusContent: some View {
        if !state.configured {
            StatusRow("questionmark.circle.fill", .yellow, "Not set up yet") {
                Text("Choose your Resolve library and a backup folder.")
            }
            Button("Open Settings", action: actions.settings)
                .buttonStyle(PanelButtonStyle(kind: .primary))
        } else if state.isBackingUp {
            HStack(spacing: 12) {
                SpectrumSpinner().frame(width: 28, height: 28).padding(.leading, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Backing up").font(.system(size: 15, weight: .semibold))
                    Text(state.phase?.rawValue ?? "Working…")
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.6))
                }
                Spacer(minLength: 0)
            }
        } else if let fire = state.pendingFireDate {
            TimelineView(.periodic(from: .now, by: 0.1)) { context in
                let remaining = max(0, fire.timeIntervalSince(context.date))
                let seconds = Int(remaining.rounded(.up))
                let fraction = state.pendingDuration > 0 ? remaining / state.pendingDuration : 0
                HStack(spacing: 14) {
                    CountdownRing(fraction: fraction, seconds: seconds)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Backing up in \(seconds)s")
                            .font(.system(size: 15, weight: .semibold))
                            .monospacedDigit()
                        Text(state.pendingAfterResolve
                             ? "Resolve just closed. Giving it a moment to finish writing."
                             : "Checking the library for changes shortly.")
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(0.6))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
            }
            Button(action: actions.startNow) {
                Label("Skip Timer, Start Now", systemImage: "forward.fill")
            }
            .buttonStyle(PanelButtonStyle(kind: .primary))
        } else if state.resolveRunning {
            StatusRow("pause.circle.fill", .orange, "Resolve is open") {
                Text("Backups are paused until you quit Resolve.")
            }
        } else if let error = state.lastError {
            StatusRow("exclamationmark.triangle.fill", .red, "Last backup failed") {
                VStack(alignment: .leading, spacing: 4) {
                    Text(error)
                    LastBackupLine(date: state.lastBackupAt, prefix: "Last good backup")
                }
            }
        } else if settings.paused {
            StatusRow("pause.circle.fill", .gray, "Automatic backups are off") {
                LastBackupLine(date: state.lastBackupAt, prefix: "Last backup")
            }
        } else {
            StatusRow("checkmark.circle.fill", .green, "Up to date") {
                VStack(alignment: .leading, spacing: 2) {
                    LastBackupLine(date: state.lastBackupAt, prefix: "Last backup")
                    if let message = state.lastMessage {
                        Text(message).foregroundColor(.white.opacity(0.4))
                    }
                }
            }
        }
    }

    // MARK: Switches

    private var switches: some View {
        VStack(spacing: 0) {
            SwitchRow(title: "Automatic backups",
                      detail: "Back up when Resolve quits",
                      isOn: Binding(get: { !settings.paused }, set: { actions.setAutomatic($0) }))
            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
            SwitchRow(title: "MD5 checksums",
                      detail: "Add checksums.md5 to each backup",
                      isOn: $settings.useMD5)
        }
        .padding(.horizontal, 14)
        .background(Card())
    }

    // MARK: Footer

    private var footerButtons: some View {
        HStack(spacing: 8) {
            IconButton(icon: "clock.arrow.circlepath", label: "Restore", action: actions.restore)
                .disabled(!state.configured)
            IconButton(icon: "folder", label: "Backups", action: actions.openFolder)
                .disabled(!state.configured)
            IconButton(icon: "gearshape", label: "Settings", action: actions.settings)
            IconButton(icon: "doc.text", label: "Log", action: actions.log)
        }
    }
}

// MARK: - Speech bubble around the panel

/// Where the bubble's arrow sits (set by the panel controller to point at the menu bar icon).
@MainActor
final class PanelLayout: ObservableObject {
    @Published var arrowX: CGFloat = BubbleMetrics.width / 2
}

/// Wraps the panel content in a black-gradient speech bubble with an arrow at the top.
struct PanelContainer: View {
    @ObservedObject var layout: PanelLayout
    let content: PanelView

    var body: some View {
        content
            .padding(.top, BubbleMetrics.arrowHeight)
            .background(
                PanelBubble(arrowX: layout.arrowX)
                    .fill(LinearGradient(colors: [Color(white: 0.18), Color(white: 0.035)],
                                         startPoint: .top, endPoint: .bottom))
            )
            .clipShape(PanelBubble(arrowX: layout.arrowX))
            .overlay(
                PanelBubble(arrowX: layout.arrowX - 0.5)
                    .stroke(Color.white.opacity(0.13), lineWidth: 1)
                    .padding(0.5)
            )
            .environment(\.colorScheme, .dark)
    }
}

/// Plain constants (kept out of the View types so they can be used anywhere).
enum BubbleMetrics {
    static let width: CGFloat = 320
    static let arrowHeight: CGFloat = 11
    static let arrowWidth: CGFloat = 24
    static let radius: CGFloat = 16
}

struct PanelBubble: Shape {
    var arrowX: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = BubbleMetrics.radius
        let half = BubbleMetrics.arrowWidth / 2
        let top = rect.minY + BubbleMetrics.arrowHeight
        let bottom = rect.maxY
        let left = rect.minX
        let right = rect.maxX
        let x = min(max(rect.minX + arrowX, left + r + half), right - r - half)

        var p = Path()
        p.move(to: CGPoint(x: left + r, y: top))
        p.addLine(to: CGPoint(x: x - half, y: top))
        // Arrow with a slightly rounded tip
        p.addArc(tangent1End: CGPoint(x: x, y: rect.minY), tangent2End: CGPoint(x: x + half, y: top), radius: 3)
        p.addLine(to: CGPoint(x: x + half, y: top))
        p.addArc(tangent1End: CGPoint(x: right, y: top), tangent2End: CGPoint(x: right, y: bottom), radius: r)
        p.addArc(tangent1End: CGPoint(x: right, y: bottom), tangent2End: CGPoint(x: left, y: bottom), radius: r)
        p.addArc(tangent1End: CGPoint(x: left, y: bottom), tangent2End: CGPoint(x: left, y: top), radius: r)
        p.addArc(tangent1End: CGPoint(x: left, y: top), tangent2End: CGPoint(x: left + r, y: top), radius: r)
        p.closeSubpath()
        return p
    }
}

// MARK: - Pieces

struct Card: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.white.opacity(0.06))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.06), lineWidth: 1)
            )
    }
}

struct StatusRow<Detail: View>: View {
    let icon: String
    let color: Color
    let title: String
    let detail: Detail

    init(_ icon: String, _ color: Color, _ title: String, @ViewBuilder detail: () -> Detail) {
        self.icon = icon
        self.color = color
        self.title = title
        self.detail = detail()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 26))
                .foregroundColor(color)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 15, weight: .semibold))
                detail
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }
}

/// "Last backup Today at 14:30 · 3 min ago", refreshed while the panel is open.
struct LastBackupLine: View {
    let date: Date?
    let prefix: String

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            Text(describe(now: context.date))
        }
    }

    private func describe(now: Date) -> String {
        guard let date = date else { return "No backups yet" }
        let absolute = DateFormatter()
        absolute.dateStyle = .medium
        absolute.timeStyle = .short
        absolute.doesRelativeDateFormatting = true
        let relative = RelativeDateTimeFormatter()
        relative.unitsStyle = .short
        return "\(prefix) \(absolute.string(from: date)) · \(relative.localizedString(for: date, relativeTo: now))"
    }
}

struct SwitchRow: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundColor(.white.opacity(0.5))
            }
            Spacer()
            Toggle(isOn: $isOn) { EmptyView() }
                .toggleStyle(BigSwitchStyle())
        }
        .padding(.vertical, 11)
    }
}

struct BigSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.75)) {
                configuration.$isOn.wrappedValue.toggle()
            }
        } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(configuration.isOn ? Color(red: 0.20, green: 0.78, blue: 0.38) : Color.white.opacity(0.16))
                    .frame(width: 52, height: 31)
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.35), radius: 1.5, y: 1)
                    .frame(width: 27, height: 27)
                    .padding(2)
            }
        }
        .buttonStyle(.plain)
    }
}

struct IconButton: View {
    let icon: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 16))
                Text(label).font(.system(size: 10, weight: .medium))
            }
        }
        .buttonStyle(PanelButtonStyle(kind: .secondary))
    }
}

struct PanelButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary }
    var kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        StyledButton(configuration: configuration, kind: kind)
    }

    struct StyledButton: View {
        let configuration: ButtonStyleConfiguration
        let kind: Kind
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: kind == .primary ? 14 : 12, weight: kind == .primary ? .semibold : .medium))
                .foregroundColor(kind == .primary ? .black : .white)
                .padding(.vertical, kind == .primary ? 11 : 9)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(fill)
                )
                .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.35)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }

        private var fill: Color {
            switch kind {
            case .primary: return Color.white.opacity(hovering && isEnabled ? 1 : 0.9)
            case .secondary: return Color.white.opacity(hovering && isEnabled ? 0.14 : 0.07)
            }
        }
    }
}

/// Live countdown ring with an RGB gradient.
struct CountdownRing: View {
    let fraction: Double
    let seconds: Int

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.12), lineWidth: 4)
            Circle()
                .trim(from: 0, to: CGFloat(min(max(fraction, 0), 1)))
                .stroke(AngularGradient(gradient: Gradient(colors: [.red, .green, .blue, .red]), center: .center),
                        style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(seconds)")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
        .frame(width: 42, height: 42)
    }
}

/// Spinning RGB arc shown while a backup runs.
struct SpectrumSpinner: View {
    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            Circle()
                .trim(from: 0, to: 0.72)
                .stroke(AngularGradient(gradient: Gradient(colors: [.red, .green, .blue, .red]), center: .center),
                        style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees((t * 300).truncatingRemainder(dividingBy: 360)))
        }
    }
}

/// The two overlapping squares. Cycles through red, green and blue while working.
struct SquaresLogo: View {
    let size: CGFloat
    let animating: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animating)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let hue = (t / 1.8).truncatingRemainder(dividingBy: 1)
            let back = animating ? Color(hue: hue, saturation: 0.85, brightness: 1) : Color.white.opacity(0.85)
            let front = animating
                ? Color(hue: (hue + 1.0 / 3.0).truncatingRemainder(dividingBy: 1), saturation: 0.85, brightness: 1)
                : Color.white
            let side = size * 0.62
            let corner = size * 0.13
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .stroke(back, lineWidth: size * 0.09)
                    .frame(width: side, height: side)
                    .offset(x: size * 0.04, y: size * 0.04)
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(front)
                    .overlay(
                        RoundedRectangle(cornerRadius: corner, style: .continuous)
                            .stroke(Color.black.opacity(0.85), lineWidth: size * 0.07)
                    )
                    .frame(width: side, height: side)
                    .offset(x: size * 0.36, y: size * 0.36)
            }
            .frame(width: size, height: size, alignment: .topLeading)
        }
    }
}
