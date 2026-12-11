import SwiftUI
import AppKit
import AgyStatusCore

struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = .active
    }
}

struct StatusDot: View {
    let color: Color
    let active: Bool
    let tickSecond: Int

    var body: some View {
        ZStack {
            if active {
                Circle()
                    .fill(color.opacity(tickSecond % 2 == 0 ? 0.35 : 0.14))
                    .frame(width: 14, height: 14)
            }
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
        }
        .frame(width: 14, height: 14)
    }
}

struct HUDView: View {
    @ObservedObject var monitor: SessionMonitor
    var onHide: () -> Void
    var onRenameRequested: (SessionStatus) -> Void

    private var visible: [SessionStatus] {
        monitor.visibleSessions
    }

    private var hasInputNeeded: Bool {
        visible.contains { $0.phase == .waitingApproval || $0.phase == .waitingAnswer || $0.phase == .error }
    }

    private var hasDone: Bool {
        visible.contains { $0.phase == .done }
    }

    private var borderColor: Color {
        if hasInputNeeded { return Color.red.opacity(0.85) }
        if hasDone { return Color.green.opacity(0.75) }
        return Color.white.opacity(0.16)
    }

    private var headerAccent: Color {
        if hasInputNeeded { return .red }
        if hasDone { return .green }
        return .cyan
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            Divider().background(Color.white.opacity(0.10))

            if visible.isEmpty {
                emptyState
            } else {
                VStack(spacing: 4) {
                    ForEach(visible) { session in
                        SessionRowView(
                            session: session,
                            displayName: monitor.label(for: session),
                            now: monitor.now,
                            compact: monitor.compactMode,
                            privacyMode: monitor.privacyMode,
                            isPinned: monitor.pinnedSessionId == session.conversationId,
                            onFocus: { TerminalFocuser.focus(session: session, customLabel: monitor.label(for: session)) },
                            onTogglePin: { monitor.togglePin(session.conversationId) },
                            onDismiss: { monitor.dismiss(session.conversationId) },
                            onRename: { onRenameRequested(session) }
                        )
                    }
                }
                .padding(6)
            }
        }
        .frame(width: monitor.compactMode ? 250 : 320)
        .background(VisualEffectBackground(material: .hudWindow, blendingMode: .behindWindow))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(borderColor, lineWidth: (hasInputNeeded || hasDone) ? 1.5 : 1.0)
        )
        .shadow(color: Color.black.opacity(0.35), radius: 12, x: 0, y: 6)
        .preferredColorScheme(.dark)
    }

    private var headerBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkle")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(headerAccent)

            Text("agy")
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)

            if monitor.pinnedSessionId != nil {
                Text("PINNED")
                    .font(.system(size: 8.5, weight: .bold, design: .rounded))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.cyan.opacity(0.22))
                    .foregroundStyle(Color.cyan)
                    .clipShape(Capsule())
            } else if monitor.needsInputCount > 0 {
                Text("\(monitor.needsInputCount) needs input")
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.red.opacity(0.26))
                    .foregroundStyle(Color.red)
                    .clipShape(Capsule())
            } else if monitor.doneCount > 0 {
                Text("\(monitor.doneCount) done")
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.green.opacity(0.24))
                    .foregroundStyle(Color.green)
                    .clipShape(Capsule())
            } else if monitor.activeCount > 0 {
                Text("\(monitor.activeCount) running")
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                monitor.compactMode.toggle()
            } label: {
                Image(systemName: monitor.compactMode ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(monitor.compactMode ? "Expand details" : "Compact mode")

            Button {
                monitor.soundEnabled.toggle()
            } label: {
                Image(systemName: monitor.soundEnabled ? "speaker.wave.2.fill" : "speaker.slash")
                    .font(.system(size: 10))
                    .foregroundStyle(monitor.soundEnabled ? .secondary : Color.gray.opacity(0.5))
            }
            .buttonStyle(.plain)
            .help(monitor.soundEnabled ? "Chime enabled (click to mute)" : "Chime muted (click to enable)")

            Button {
                onHide()
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Hide window (stays in menu bar)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private var emptyState: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color.gray.opacity(0.5))
                .frame(width: 7, height: 7)
            Text("No active agy sessions")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
    }
}

struct SessionRowView: View {
    let session: SessionStatus
    let displayName: String
    let now: Date
    let compact: Bool
    let privacyMode: Bool
    let isPinned: Bool
    var onFocus: () -> Void
    var onTogglePin: () -> Void
    var onDismiss: () -> Void
    var onRename: () -> Void

    @State private var isHovered = false

    private var accentColor: Color {
        switch session.phase {
        case .running, .toolRunning:
            return .cyan
        case .waitingApproval, .waitingAnswer, .error:
            return .red
        case .done:
            return .green
        case .idle:
            return .gray
        }
    }

    private var rowBackground: Color {
        if isHovered {
            return Color.white.opacity(0.11)
        }
        switch session.phase {
        case .waitingApproval, .waitingAnswer, .error:
            return Color.red.opacity(0.20)
        case .done:
            return Color.green.opacity(0.14)
        default:
            return Color.white.opacity(0.04)
        }
    }

    private var elapsedBadge: String {
        let elapsed = max(0, Int(now.timeIntervalSince(session.phaseChangedAt)))
        let formatted = formatDuration(elapsed)
        switch session.phase {
        case .running:
            return formatted
        case .toolRunning:
            return formatted
        case .waitingApproval:
            return "APPROVE · \(formatted)"
        case .waitingAnswer:
            return "ASK · \(formatted)"
        case .done:
            return "DONE · \(formatted)"
        case .error:
            return "ERROR · \(formatted)"
        case .idle:
            return formatted
        }
    }

    private var subtitleText: String {
        if privacyMode {
            return session.phase.label
        }
        if let detail = session.detail, !detail.isEmpty {
            return detail
        }
        if let snippet = session.lastSnippet, !snippet.isEmpty {
            return snippet
        }
        return session.phase.label
    }

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            StatusDot(
                color: accentColor,
                active: session.phase.isActive || session.phase == .waitingApproval || session.phase == .waitingAnswer,
                tickSecond: Int(now.timeIntervalSince1970)
            )
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(displayName)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if isHovered {
                        HStack(spacing: 4) {
                            Button(action: onTogglePin) {
                                Image(systemName: isPinned ? "pin.fill" : "pin")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(isPinned ? Color.cyan : .secondary)
                            }
                            .buttonStyle(.plain)
                            .help(isPinned ? "Unpin session" : "Pin only this session")

                            Button(action: onDismiss) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Dismiss until next activity")
                        }
                    } else {
                        Text(elapsedBadge)
                            .font(.system(size: 10, weight: session.phase.needsAttention ? .bold : .medium, design: .monospaced))
                            .foregroundStyle(session.phase.needsAttention ? accentColor : .secondary)
                            .lineLimit(1)
                    }
                }

                if !compact {
                    Text(subtitleText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(session.phase.needsAttention ? Color.white.opacity(0.88) : .secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, compact ? 5 : 6)
        .background(rowBackground)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture {
            onFocus()
        }
        .contextMenu {
            Button("Focus Terminal") { onFocus() }
            Button(isPinned ? "Unpin Session" : "Pin Session") { onTogglePin() }
            Button("Rename Label…") { onRename() }
            Divider()
            Button("Dismiss") { onDismiss() }
        }
    }

    private func formatDuration(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        let mins = seconds / 60
        let secs = seconds % 60
        if mins < 60 {
            return mins < 10 ? "\(mins)m \(secs)s" : "\(mins)m"
        }
        let hrs = mins / 60
        let remMins = mins % 60
        return "\(hrs)h \(remMins)m"
    }
}
