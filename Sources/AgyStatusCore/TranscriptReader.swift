import Foundation

public struct TranscriptSnapshot: Sendable {
    public var phase: SessionPhase
    public var detail: String?
    public var activeTool: String?
    public var lastSnippet: String?
    public var lastUserInput: String?
    public var modelName: String?
    public var cwd: String?
    public var updatedAt: Date
}

public enum TranscriptReader {

    /// Reads only the tail of a transcript.jsonl file (fast even for large transcripts).
    public static func readSnapshot(at path: String, maxBytes: Int = 131_072) -> TranscriptSnapshot? {
        let url = URL(fileURLWithPath: path)
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let fileModDate = (attrs?[.modificationDate] as? Date) ?? Date()
        let fileSize = (attrs?[.size] as? UInt64) ?? 0

        let offset: UInt64 = fileSize > UInt64(maxBytes) ? fileSize - UInt64(maxBytes) : 0
        if offset > 0 {
            try? handle.seek(toOffset: offset)
        }
        guard let data = try? handle.readToEnd(), !data.isEmpty,
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }

        var lines = text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if offset > 0 && !lines.isEmpty {
            // First line may be partial due to seeking mid-file.
            lines.removeFirst()
        }
        guard !lines.isEmpty else { return nil }

        var parsedEntries: [[String: Any]] = []
        for line in lines {
            guard let lineData = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                continue
            }
            parsedEntries.append(obj)
        }
        guard let last = parsedEntries.last else { return nil }

        let lastType = (last["type"] as? String) ?? ""
        let lastStatus = (last["status"] as? String) ?? ""
        let lastDate = parseDate(last["created_at"] as? String) ?? fileModDate

        var modelName: String?
        var lastUserInput: String?
        var lastSnippet: String?
        var inferredCwd: String?

        for entry in parsedEntries.reversed() {
            if modelName == nil, let m = entry["model"] as? String, !m.isEmpty {
                modelName = m
            }
            let t = (entry["type"] as? String) ?? ""
            if lastUserInput == nil, t == "USER_INPUT", let content = entry["content"] as? String {
                lastUserInput = extractUserRequest(from: content)
            }
            if lastSnippet == nil, t == "PLANNER_RESPONSE",
               let content = entry["content"] as? String,
               !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lastSnippet = cleanSnippet(content)
            }
            if inferredCwd == nil, let toolCalls = entry["tool_calls"] as? [[String: Any]] {
                for call in toolCalls {
                    if let args = call["args"] as? [String: Any] {
                        for key in ["Path", "Cwd", "Directory"] {
                            if let raw = args[key] as? String {
                                let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                                if cleaned.hasPrefix("/Users/") && !cleaned.contains("/.gemini/") {
                                    inferredCwd = inferProjectRoot(from: cleaned)
                                    break
                                }
                            }
                        }
                    }
                    if inferredCwd != nil { break }
                }
            }
        }

        var phase: SessionPhase = .idle
        var detail: String?
        var activeTool: String?

        // Check for unfinished tool calls from the latest PLANNER_RESPONSE
        // (including when some parallel tools already completed and emitted GENERIC steps)
        let pendingCalls = findPendingToolCalls(in: parsedEntries)
        let waitAge = Date().timeIntervalSince(fileModDate)

        if !pendingCalls.isEmpty {
            if let askCall = pendingCalls.first(where: { ($0["name"] as? String) == "ask_question" }) {
                phase = .waitingAnswer
                activeTool = "ask_question"
                detail = extractAskQuestionSummary(askCall) ?? "Waiting for your answer"
            } else {
                let targetCall = pendingCalls.first(where: { approvalWaitThreshold(for: $0) != nil }) ?? pendingCalls[0]
                let toolName = (targetCall["name"] as? String) ?? "tool"
                let args = targetCall["args"] as? [String: Any]
                let summary = summarizeToolCall(name: toolName, args: args)
                activeTool = toolName

                if let threshold = approvalWaitThreshold(for: targetCall), waitAge >= threshold {
                    phase = .waitingApproval
                    detail = "Approve: \(summary)"
                } else {
                    phase = .toolRunning
                    detail = summary
                }
            }
        } else {
            switch lastType {
            case "PLANNER_RESPONSE":
                if lastStatus == "DONE" {
                    phase = .done
                    detail = lastSnippet ?? "Turn complete"
                } else {
                    phase = .running
                    detail = "Thinking…"
                }

            case "USER_INPUT":
                phase = .running
                detail = "Thinking…"

            case "GENERIC":
                if lastStatus == "ERROR" {
                    phase = .running
                    detail = "Handling tool error…"
                } else {
                    phase = .running
                    detail = "Processing tool result…"
                }

            case "ERROR_MESSAGE":
                phase = .error
                detail = (last["error"] as? String).map { cleanSnippet($0) } ?? "Error occurred"

            default:
                phase = .idle
                detail = lastSnippet
            }
        }

        // If transcript claims "running" or "toolRunning" but hasn't been touched in > 20 minutes, treat as stale/idle
        if (phase == .running || phase == .toolRunning) && waitAge > 1200 {
            phase = .idle
            detail = lastSnippet ?? "Inactive"
        }

        return TranscriptSnapshot(
            phase: phase,
            detail: detail,
            activeTool: activeTool,
            lastSnippet: lastSnippet,
            lastUserInput: lastUserInput,
            modelName: modelName,
            cwd: inferredCwd,
            updatedAt: max(lastDate, fileModDate)
        )
    }

    /// Walks back across trailing GENERIC tool-result entries to see if the preceding PLANNER_RESPONSE
    /// still has unfinished tool_calls (e.g. a run_command paused on a permission prompt).
    private static func findPendingToolCalls(in entries: [[String: Any]]) -> [[String: Any]] {
        var idx = entries.count - 1
        var completedCount = 0
        while idx >= 0 {
            let t = (entries[idx]["type"] as? String) ?? ""
            if t == "GENERIC" {
                completedCount += 1
                idx -= 1
            } else {
                break
            }
        }
        guard idx >= 0 else { return [] }
        let candidate = entries[idx]
        guard (candidate["type"] as? String) == "PLANNER_RESPONSE",
              let toolCalls = candidate["tool_calls"] as? [[String: Any]],
              completedCount < toolCalls.count else {
            return []
        }
        return Array(toolCalls[completedCount...])
    }

    /// Returns the number of seconds after which an unfinished tool call is almost certainly
    /// waiting for user permission approval (nil for long-running tools that don't prompt).
    private static func approvalWaitThreshold(for call: [String: Any]) -> TimeInterval? {
        let name = (call["name"] as? String) ?? ""
        let args = call["args"] as? [String: Any]
        switch name {
        case "run_command":
            // Approved run_command backgrounds itself after WaitMsBeforeAsync (max 10s).
            if let raw = args?["WaitMsBeforeAsync"] as? String,
               let ms = Double(raw.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))) {
                return max(ms / 1000.0 + 3.0, 8.0)
            }
            if let ms = args?["WaitMsBeforeAsync"] as? Double {
                return max(ms / 1000.0 + 3.0, 8.0)
            }
            return 13.0
        case "write_file", "edit_file", "read_file":
            return 6.0
        case "search_web", "invoke_subagent", "run_workflow", "update_steps":
            return nil
        default:
            return 15.0
        }
    }

    /// Checks the header of line 1 in a transcript to detect subagent sessions
    /// (which start with source="SYSTEM", type="SYSTEM_MESSAGE" instead of USER_INPUT).
    public static func isSubagentTranscript(at path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 512),
              let prefix = String(data: data, encoding: .utf8) else {
            return false
        }
        let header = prefix.components(separatedBy: "\"content\":").first ?? prefix
        return header.contains("\"source\":\"SYSTEM\"") && header.contains("\"type\":\"SYSTEM_MESSAGE\"")
    }

    public static func scanRecentTranscripts(withinSeconds: TimeInterval = 6 * 3600) -> [SessionStatus] {
        let fm = FileManager.default
        let brain = AgyStatusPaths.brainDir
        guard let dirs = try? fm.contentsOfDirectory(
            at: brain,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let cutoff = Date().addingTimeInterval(-withinSeconds)
        var results: [SessionStatus] = []

        for dir in dirs {
            let transcriptURL = dir
                .appendingPathComponent(".system_generated/logs/transcript.jsonl")
            guard let attrs = try? fm.attributesOfItem(atPath: transcriptURL.path),
                  let modDate = attrs[.modificationDate] as? Date,
                  modDate >= cutoff else {
                continue
            }

            let conversationId = dir.lastPathComponent
            if isSubagentTranscript(at: transcriptURL.path) { continue }
            guard let snap = readSnapshot(at: transcriptURL.path) else { continue }

            let status = SessionStatus(
                conversationId: conversationId,
                title: nil,
                cwd: snap.cwd,
                modelName: snap.modelName,
                phase: snap.phase,
                detail: snap.detail,
                activeTool: snap.activeTool,
                lastUserInput: snap.lastUserInput,
                lastSnippet: snap.lastSnippet,
                transcriptPath: transcriptURL.path,
                fullyIdle: snap.phase == .done || snap.phase == .idle,
                terminationReason: nil,
                terminalApp: nil,
                itermSessionId: nil,
                updatedAt: snap.updatedAt,
                phaseChangedAt: snap.updatedAt,
                source: "transcript"
            )
            results.append(status)
        }

        return results
    }

    private static func parseDate(_ str: String?) -> Date? {
        guard let str else { return nil }
        let withFrac = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        if let d = try? withFrac.parse(str) { return d }
        let basic = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
        return try? basic.parse(str)
    }

    public static func cleanSnippet(_ raw: String, maxLength: Int = 110) -> String {
        let lines = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("---") && !$0.hasPrefix("```") }
        let first = lines.first ?? raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = first
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: #"^#+\s*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if stripped.count <= maxLength {
            return stripped
        }
        return String(stripped.prefix(maxLength - 1)) + "…"
    }

    private static func extractUserRequest(from content: String) -> String {
        if let start = content.range(of: "<USER_REQUEST>"),
           let end = content.range(of: "</USER_REQUEST>", range: start.upperBound..<content.endIndex) {
            return cleanSnippet(String(content[start.upperBound..<end.lowerBound]), maxLength: 90)
        }
        return cleanSnippet(content, maxLength: 90)
    }

    private static func extractAskQuestionSummary(_ call: [String: Any]) -> String? {
        guard let args = call["args"] as? [String: Any] else { return nil }
        if let rawQuestions = args["questions"] as? String {
            // Try to pull first "question":"..."
            if let range = rawQuestions.range(of: #""question"\s*:\s*"([^"]+)""#, options: .regularExpression) {
                let match = String(rawQuestions[range])
                if let qStart = match.range(of: ":") {
                    let val = match[qStart.upperBound...]
                        .trimmingCharacters(in: CharacterSet(charactersIn: " \""))
                    if !val.isEmpty { return cleanSnippet(val, maxLength: 95) }
                }
            }
        }
        return nil
    }

    public static func summarizeToolCall(name: String, args: [String: Any]?) -> String {
        if name == "run_command" {
            if let summary = args?["toolSummary"] as? String {
                let s = summary.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                if !s.isEmpty { return s }
            }
            if let cmd = args?["CommandLine"] as? String {
                let c = cmd.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                return "cmd: \(cleanSnippet(c, maxLength: 60))"
            }
            return "Running command"
        }
        if name == "read_file" || name == "write_file" || name == "edit_file" {
            if let path = args?["Path"] as? String {
                let cleaned = path.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                let base = URL(fileURLWithPath: cleaned).lastPathComponent
                let verb = name == "read_file" ? "Reading" : (name == "write_file" ? "Writing" : "Editing")
                return "\(verb) \(base)"
            }
        }
        if name == "ask_question" {
            return "Waiting for your answer"
        }
        return name.replacingOccurrences(of: "_", with: " ")
    }

    private static func inferProjectRoot(from filePath: String) -> String {
        var url = URL(fileURLWithPath: filePath)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
            url.deleteLastPathComponent()
        }
        // Walk up to find .git or stop at /Users/<user>/Dev/<project>
        var probe = url
        for _ in 0..<8 {
            let gitDir = probe.appendingPathComponent(".git")
            if FileManager.default.fileExists(atPath: gitDir.path) {
                return probe.path
            }
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path || parent.path == "/Users" || parent.path == "/" {
                break
            }
            probe = parent
        }
        return url.path
    }
}
