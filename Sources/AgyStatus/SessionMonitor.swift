import Foundation
import AppKit
import Combine
import AgyStatusCore

@MainActor
final class SessionMonitor: ObservableObject {
    @Published private(set) var sessions: [SessionStatus] = []
    @Published var now: Date = Date()
    @Published var pinnedSessionId: String? {
        didSet { UserDefaults.standard.set(pinnedSessionId, forKey: Keys.pinnedSessionId) }
    }
    @Published var soundEnabled: Bool {
        didSet { UserDefaults.standard.set(soundEnabled, forKey: Keys.soundEnabled) }
    }
    @Published var compactMode: Bool {
        didSet { UserDefaults.standard.set(compactMode, forKey: Keys.compactMode) }
    }
    @Published var showIdleSessions: Bool {
        didSet { UserDefaults.standard.set(showIdleSessions, forKey: Keys.showIdleSessions) }
    }
    @Published var privacyMode: Bool {
        didSet { UserDefaults.standard.set(privacyMode, forKey: Keys.privacyMode) }
    }
    @Published var customLabels: [String: String] {
        didSet { UserDefaults.standard.set(customLabels, forKey: Keys.customLabels) }
    }
    @Published var dismissedAt: [String: TimeInterval] {
        didSet { UserDefaults.standard.set(dismissedAt, forKey: Keys.dismissedAt) }
    }

    private enum Keys {
        static let pinnedSessionId = "agy_status.pinnedSessionId"
        static let soundEnabled = "agy_status.soundEnabled"
        static let compactMode = "agy_status.compactMode"
        static let showIdleSessions = "agy_status.showIdleSessions"
        static let privacyMode = "agy_status.privacyMode"
        static let customLabels = "agy_status.customLabels"
        static let dismissedAt = "agy_status.dismissedAt"
    }

    private var previousPhases: [String: SessionPhase] = [:]
    private var hasInitialized = false
    private var pollTimer: Timer?
    private var tickTimer: Timer?
    private var distributedObserver: NSObjectProtocol?

    var onMenuBarNeedsUpdate: (() -> Void)?

    init() {
        let ud = UserDefaults.standard
        self.pinnedSessionId = ud.string(forKey: Keys.pinnedSessionId)
        self.soundEnabled = ud.object(forKey: Keys.soundEnabled) as? Bool ?? true
        self.compactMode = ud.object(forKey: Keys.compactMode) as? Bool ?? false
        self.showIdleSessions = ud.object(forKey: Keys.showIdleSessions) as? Bool ?? false
        self.privacyMode = ud.object(forKey: Keys.privacyMode) as? Bool ?? false
        self.customLabels = (ud.dictionary(forKey: Keys.customLabels) as? [String: String]) ?? [:]
        self.dismissedAt = (ud.dictionary(forKey: Keys.dismissedAt) as? [String: TimeInterval]) ?? [:]
    }

    func start() {
        refresh()

        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: AgyStatusPaths.notificationName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }

        pollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }

        tickTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.now = Date()
            }
        }
    }

    func stop() {
        pollTimer?.invalidate()
        tickTimer?.invalidate()
        if let obs = distributedObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
        }
    }

    func label(for session: SessionStatus) -> String {
        if let custom = customLabels[session.conversationId]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return custom
        }
        return session.displayName
    }

    func setCustomLabel(_ newLabel: String, for conversationId: String) {
        let trimmed = newLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            customLabels.removeValue(forKey: conversationId)
        } else {
            customLabels[conversationId] = trimmed
        }
    }

    func togglePin(_ conversationId: String) {
        if pinnedSessionId == conversationId {
            pinnedSessionId = nil
        } else {
            pinnedSessionId = conversationId
        }
    }

    func dismiss(_ conversationId: String) {
        dismissedAt[conversationId] = Date().timeIntervalSince1970
        if pinnedSessionId == conversationId {
            pinnedSessionId = nil
        }
        refresh()
    }

    func clearDismissed() {
        dismissedAt.removeAll()
        refresh()
    }

    private static let recencyWindowSeconds: TimeInterval = 15 * 60 // 15 minutes

    var visibleSessions: [SessionStatus] {
        let cutoff = now.addingTimeInterval(-Self.recencyWindowSeconds)
        let filtered = sessions.filter { session in
            // Always show if pinned
            if pinnedSessionId == session.conversationId { return true }
            // Filter dismissed unless updated since dismissal
            if let dismissed = dismissedAt[session.conversationId],
               session.updatedAt.timeIntervalSince1970 <= dismissed + 1.0 {
                return false
            }
            // Only show sessions updated within the last 15 minutes
            guard session.updatedAt >= cutoff else {
                return false
            }
            if !showIdleSessions && session.phase == .idle {
                return false
            }
            return true
        }

        if let pinned = pinnedSessionId,
           let match = filtered.first(where: { $0.conversationId == pinned }) {
            return [match]
        }

        return Array(filtered.prefix(6))
    }

    var needsInputCount: Int {
        visibleSessions.filter {
            $0.phase == .waitingApproval || $0.phase == .waitingAnswer || $0.phase == .error
        }.count
    }

    var doneCount: Int {
        visibleSessions.filter { $0.phase == .done }.count
    }

    var attentionCount: Int {
        visibleSessions.filter { $0.phase.needsAttention }.count
    }

    var activeCount: Int {
        visibleSessions.filter { $0.phase.isActive }.count
    }

    func refresh() {
        let hookSessions = SessionStore.loadAllHookSessions()
        let transcriptSessions = TranscriptReader.scanRecentTranscripts(withinSeconds: Self.recencyWindowSeconds)

        var merged: [String: SessionStatus] = [:]

        // Seed with recent transcript sessions (covers already-running sessions & active tool calls)
        for ts in transcriptSessions {
            merged[ts.conversationId] = ts
        }

        // Overlay hook sessions (richer metadata + exact lifecycle events)
        for hs in hookSessions {
            if let tp = hs.transcriptPath, TranscriptReader.isSubagentTranscript(at: tp) {
                continue
            }
            if let ts = merged[hs.conversationId] {
                let transcriptHasToolOrWait = hs.phase == .running
                    && hs.fullyIdle != false
                    && (ts.phase == .toolRunning || ts.phase == .waitingApproval || ts.phase == .waitingAnswer)
                    && ts.updatedAt >= hs.updatedAt.addingTimeInterval(-5.0)

                let transcriptIsStrictlyNewer = hs.fullyIdle != false
                    && ts.updatedAt > hs.updatedAt.addingTimeInterval(2.0)

                if transcriptHasToolOrWait || transcriptIsStrictlyNewer {
                    var combined = ts
                    combined.title = hs.title ?? ts.title
                    combined.cwd = hs.cwd ?? ts.cwd
                    combined.terminalApp = hs.terminalApp
                    combined.itermSessionId = hs.itermSessionId
                    combined.phaseChangedAt = (ts.phase == hs.phase) ? hs.phaseChangedAt : ts.updatedAt
                    merged[hs.conversationId] = combined
                } else {
                    var combined = hs
                    if combined.lastSnippet == nil { combined.lastSnippet = ts.lastSnippet }
                    if combined.cwd == nil { combined.cwd = ts.cwd }
                    if combined.modelName == nil { combined.modelName = ts.modelName }
                    merged[hs.conversationId] = combined
                }
            } else {
                // Keep hook sessions within the 15-minute window (or if pinned)
                if pinnedSessionId == hs.conversationId || Date().timeIntervalSince(hs.updatedAt) <= Self.recencyWindowSeconds {
                    merged[hs.conversationId] = hs
                }
            }
        }

        // Sort: waiting/error first, then active running, then most recently updated
        let sorted = merged.values.sorted { a, b in
            let pa = priority(a.phase)
            let pb = priority(b.phase)
            if pa != pb { return pa < pb }
            return a.updatedAt > b.updatedAt
        }

        // Detect active -> needsAttention transition for chime
        if hasInitialized && soundEnabled {
            var shouldChime = false
            for session in sorted {
                if let prev = previousPhases[session.conversationId],
                   prev.isActive && session.phase.needsAttention {
                    shouldChime = true
                    break
                }
            }
            if shouldChime {
                playChime()
            }
        }

        for session in sorted {
            previousPhases[session.conversationId] = session.phase
        }
        hasInitialized = true

        if self.sessions != sorted {
            self.sessions = sorted
        }
        onMenuBarNeedsUpdate?()
    }

    private func priority(_ phase: SessionPhase) -> Int {
        switch phase {
        case .waitingApproval, .waitingAnswer: return 0
        case .error: return 1
        case .done: return 2
        case .running, .toolRunning: return 3
        case .idle: return 4
        }
    }

    private func playChime() {
        if let sound = NSSound(named: NSSound.Name("Glass")) {
            sound.volume = 0.45
            sound.play()
        } else {
            NSSound.beep()
        }
    }
}
