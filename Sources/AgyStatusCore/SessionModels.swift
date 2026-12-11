import Foundation

public enum SessionPhase: String, Codable, Sendable, Equatable {
    case running
    case toolRunning = "tool_running"
    case waitingApproval = "waiting_approval"
    case waitingAnswer = "waiting_answer"
    case done
    case error
    case idle

    public var needsAttention: Bool {
        switch self {
        case .waitingApproval, .waitingAnswer, .done, .error:
            return true
        case .running, .toolRunning, .idle:
            return false
        }
    }

    public var isActive: Bool {
        switch self {
        case .running, .toolRunning:
            return true
        default:
            return false
        }
    }

    public var label: String {
        switch self {
        case .running: return "Thinking"
        case .toolRunning: return "Running tool"
        case .waitingApproval: return "Waiting for approval"
        case .waitingAnswer: return "Waiting for answer"
        case .done: return "Done — waiting"
        case .error: return "Error"
        case .idle: return "Idle"
        }
    }
}

public struct SessionStatus: Codable, Sendable, Identifiable, Equatable {
    public var id: String { conversationId }

    public var conversationId: String
    public var title: String?
    public var cwd: String?
    public var modelName: String?
    public var phase: SessionPhase
    public var detail: String?
    public var activeTool: String?
    public var lastUserInput: String?
    public var lastSnippet: String?
    public var transcriptPath: String?
    public var fullyIdle: Bool?
    public var terminationReason: String?
    public var terminalApp: String?
    public var itermSessionId: String?
    public var updatedAt: Date
    public var phaseChangedAt: Date
    public var source: String // "hook" or "transcript"

    public init(
        conversationId: String,
        title: String? = nil,
        cwd: String? = nil,
        modelName: String? = nil,
        phase: SessionPhase,
        detail: String? = nil,
        activeTool: String? = nil,
        lastUserInput: String? = nil,
        lastSnippet: String? = nil,
        transcriptPath: String? = nil,
        fullyIdle: Bool? = nil,
        terminationReason: String? = nil,
        terminalApp: String? = nil,
        itermSessionId: String? = nil,
        updatedAt: Date = Date(),
        phaseChangedAt: Date = Date(),
        source: String = "hook"
    ) {
        self.conversationId = conversationId
        self.title = title
        self.cwd = cwd
        self.modelName = modelName
        self.phase = phase
        self.detail = detail
        self.activeTool = activeTool
        self.lastUserInput = lastUserInput
        self.lastSnippet = lastSnippet
        self.transcriptPath = transcriptPath
        self.fullyIdle = fullyIdle
        self.terminationReason = terminationReason
        self.terminalApp = terminalApp
        self.itermSessionId = itermSessionId
        self.updatedAt = updatedAt
        self.phaseChangedAt = phaseChangedAt
        self.source = source
    }

    public var displayName: String {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if let cwd = cwd, !cwd.isEmpty {
            return URL(fileURLWithPath: cwd).lastPathComponent
        }
        return String(conversationId.prefix(8))
    }

    public var workspaceLabel: String? {
        guard let cwd = cwd, !cwd.isEmpty else { return nil }
        let name = URL(fileURLWithPath: cwd).lastPathComponent
        if name == displayName { return nil }
        return name
    }
}

public enum AgyStatusPaths {
    public static let notificationName = Notification.Name("io.github.sparrownet.agy-status.updated")

    public static var cacheRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/agy-status", isDirectory: true)
    }

    public static var sessionsDir: URL {
        cacheRoot.appendingPathComponent("sessions", isDirectory: true)
    }

    public static var geminiRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini", isDirectory: true)
    }

    public static var brainDir: URL {
        geminiRoot.appendingPathComponent("antigravity-cli/brain", isDirectory: true)
    }

    /// Strict allowlist for conversationId to prevent path traversal or special filename collisions.
    public static func sanitizedConversationId(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 128 else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return trimmed
    }

    /// Validates that a transcript path resolves strictly inside ~/.gemini/.
    public static func validatedTranscriptPath(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        let resolved = URL(fileURLWithPath: raw).standardizedFileURL.resolvingSymlinksInPath()
        let base = geminiRoot.standardizedFileURL.resolvingSymlinksInPath()
        let basePrefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
        guard resolved.path.hasPrefix(basePrefix) else { return nil }
        return resolved.path
    }

    public static func sessionFile(for conversationId: String) -> URL? {
        guard let safe = sanitizedConversationId(conversationId) else { return nil }
        let candidate = sessionsDir.appendingPathComponent("\(safe).json").standardizedFileURL
        let dirPrefix = sessionsDir.standardizedFileURL.path + "/"
        guard candidate.path.hasPrefix(dirPrefix) else { return nil }
        return candidate
    }

    public static func ensureDirectories() throws {
        let fm = FileManager.default
        let attrs: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try fm.createDirectory(at: cacheRoot, withIntermediateDirectories: true, attributes: attrs)
        try fm.createDirectory(at: sessionsDir, withIntermediateDirectories: true, attributes: attrs)
        try? fm.setAttributes(attrs, ofItemAtPath: cacheRoot.path)
        try? fm.setAttributes(attrs, ofItemAtPath: sessionsDir.path)
    }
}

public enum SessionStore {
    private static func makeEncoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return enc
    }

    private static func makeDecoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }

    public static func read(conversationId: String) -> SessionStatus? {
        guard let url = AgyStatusPaths.sessionFile(for: conversationId),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? makeDecoder().decode(SessionStatus.self, from: data)
    }

    public static func write(_ status: SessionStatus) throws {
        try AgyStatusPaths.ensureDirectories()
        guard let url = AgyStatusPaths.sessionFile(for: status.conversationId) else { return }
        let tmp = AgyStatusPaths.sessionsDir
            .appendingPathComponent(".tmp.\(UUID().uuidString)")
        let data = try makeEncoder().encode(status)
        FileManager.default.createFile(
            atPath: tmp.path,
            contents: data,
            attributes: [.posixPermissions: 0o600]
        )
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public static func delete(conversationId: String) {
        guard let url = AgyStatusPaths.sessionFile(for: conversationId) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Removes stale session cache files older than maxAgeSeconds (default 24h).
    public static func pruneStaleSessions(olderThan maxAgeSeconds: TimeInterval = 24 * 3600) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: AgyStatusPaths.sessionsDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let cutoff = Date().addingTimeInterval(-maxAgeSeconds)
        for file in files where file.pathExtension == "json" {
            if let values = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
               let modDate = values.contentModificationDate,
               modDate < cutoff {
                try? fm.removeItem(at: file)
            }
        }
    }

    public static func loadAllHookSessions() -> [SessionStatus] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: AgyStatusPaths.sessionsDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let decoder = makeDecoder()
        var results: [SessionStatus] = []
        for file in files where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file),
               let session = try? decoder.decode(SessionStatus.self, from: data) {
                results.append(session)
            }
        }
        return results
    }
}
