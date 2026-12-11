import Foundation
import AgyStatusCore

// Fast hook handler for Antigravity lifecycle events.
// Reads camelCase JSON from stdin, updates ~/.cache/agy-status/sessions/<id>.json,
// broadcasts a DistributedNotification for instant HUD refresh, and emits valid hook JSON on stdout.

private func emitHookOutput(for eventName: String) {
    if eventName == "Stop" {
        FileHandle.standardOutput.write(Data("{\"decision\":\"stop\"}\n".utf8))
    } else {
        FileHandle.standardOutput.write(Data("{}\n".utf8))
    }
}

/// Validates ANTIGRAVITY_LS_ADDRESS as strictly loopback (localhost / 127.0.0.1 / ::1) with a valid port,
/// preventing CSRF token leakage to any non-local host.
private func validatedLocalServiceURL(from address: String) -> URL? {
    let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          !trimmed.contains("/"),
          !trimmed.contains("@"),
          !trimmed.contains("?"),
          !trimmed.contains("#"),
          let parsed = URLComponents(string: "http://\(trimmed)"),
          let host = parsed.host?.lowercased(),
          (host == "localhost" || host == "127.0.0.1" || host == "::1"),
          let port = parsed.port,
          (1...65535).contains(port) else {
        return nil
    }

    var components = URLComponents()
    components.scheme = "http"
    components.host = host
    components.port = port
    components.path = "/product.v1.ConversationService/GetConversation"
    return components.url
}

private func fetchConversationTitle(conversationId: String) -> String? {
    let env = ProcessInfo.processInfo.environment
    guard let address = env["ANTIGRAVITY_LS_ADDRESS"],
          let csrf = env["ANTIGRAVITY_CSRF_TOKEN"], !csrf.isEmpty,
          let url = validatedLocalServiceURL(from: address) else {
        return nil
    }

    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.timeoutInterval = 0.25
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
    request.setValue(csrf, forHTTPHeaderField: "x-antigravity-csrf-token")
    request.httpBody = try? JSONSerialization.data(withJSONObject: ["conversationId": conversationId])

    final class Box: @unchecked Sendable {
        var title: String?
    }
    let box = Box()
    let sem = DispatchSemaphore(value: 0)

    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 0.25
    config.timeoutIntervalForResource = 0.30
    let session = URLSession(configuration: config)

    session.dataTask(with: request) { data, _, _ in
        defer { sem.signal() }
        guard let data,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        let conv = (json["conversation"] as? [String: Any]) ?? json
        if let annotations = conv["annotations"] as? [String: Any],
           let t = annotations["title"] as? String,
           !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            box.title = t.trimmingCharacters(in: .whitespacesAndNewlines)
            return
        }
        if let state = conv["state"] as? [String: Any],
           let summary = state["summary"] as? String,
           !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            box.title = TranscriptReader.cleanSnippet(summary, maxLength: 42)
        }
    }.resume()

    _ = sem.wait(timeout: .now() + .milliseconds(300))
    return box.title
}

private func appendDebugEventLog(_ line: String) {
    guard ProcessInfo.processInfo.environment["AGY_STATUS_DEBUG"] == "1" else { return }
    let url = AgyStatusPaths.cacheRoot.appendingPathComponent("events.log")
    try? AgyStatusPaths.ensureDirectories()
    let ts = ISO8601DateFormatter().string(from: Date())
    let entry = Data("[\(ts)] \(line)\n".utf8)

    let fm = FileManager.default
    // Rotate if log exceeds 256 KB
    if let attrs = try? fm.attributesOfItem(atPath: url.path),
       let size = attrs[.size] as? UInt64,
       size > 262_144 {
        try? fm.removeItem(at: url)
    }

    if fm.fileExists(atPath: url.path),
       let handle = try? FileHandle(forWritingTo: url) {
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: entry)
        try? handle.close()
    } else {
        fm.createFile(atPath: url.path, contents: entry, attributes: [.posixPermissions: 0o600])
    }
}

private func run() {
    let inputData = FileHandle.standardInput.readDataToEndOfFile()
    guard !inputData.isEmpty,
          let payload = try? JSONSerialization.jsonObject(with: inputData) as? [String: Any] else {
        FileHandle.standardOutput.write(Data("{}\n".utf8))
        return
    }

    let eventName = (payload["hookEventName"] as? String) ?? ""
    defer { emitHookOutput(for: eventName) }

    guard let rawConversationId = payload["conversationId"] as? String,
          let conversationId = AgyStatusPaths.sanitizedConversationId(rawConversationId) else {
        return
    }

    let validatedTranscript = AgyStatusPaths.validatedTranscriptPath(payload["transcriptPath"] as? String)
    if let tp = validatedTranscript, TranscriptReader.isSubagentTranscript(at: tp) {
        return
    }

    let existing = SessionStore.read(conversationId: conversationId)
    let env = ProcessInfo.processInfo.environment

    let cwd = (payload["cwd"] as? String)
        ?? (payload["workspacePaths"] as? [String])?.first
        ?? existing?.cwd
    let transcriptPath = validatedTranscript ?? existing?.transcriptPath
    let modelName = (payload["modelName"] as? String) ?? existing?.modelName
    let lastUserInput: String? = {
        if let raw = payload["lastUserInput"] as? String, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return TranscriptReader.cleanSnippet(raw, maxLength: 90)
        }
        return existing?.lastUserInput
    }()

    let terminalApp = env["TERM_PROGRAM"] ?? existing?.terminalApp
    let itermSessionId = env["ITERM_SESSION_ID"] ?? existing?.itermSessionId

    var phase = existing?.phase ?? .idle
    var detail = existing?.detail
    var activeTool = existing?.activeTool
    var lastSnippet = existing?.lastSnippet
    var fullyIdle = existing?.fullyIdle
    var terminationReason = existing?.terminationReason

    switch eventName {
    case "SessionStart":
        phase = .idle
        detail = "Session started"
        activeTool = nil
        SessionStore.pruneStaleSessions()

    case "PreInvocation":
        phase = .running
        detail = "Thinking…"
        activeTool = nil
        terminationReason = nil
        fullyIdle = nil

    case "PostToolUse":
        let err = payload["error"] as? String
        phase = .running
        activeTool = nil
        if let err, !err.isEmpty {
            detail = "Tool error — continuing…"
        } else {
            detail = "Thinking…"
        }

    case "PostInvocation":
        // Do not overwrite terminal states; PostInvocation can fire at end of a final response.
        break

    case "Stop":
        let reason = (payload["terminationReason"] as? String) ?? "NO_TOOL_CALL"
        let err = payload["error"] as? String
        let idle = (payload["fullyIdle"] as? Bool) ?? true
        terminationReason = reason
        fullyIdle = idle
        activeTool = nil

        if let transcriptPath, let snap = TranscriptReader.readSnapshot(at: transcriptPath) {
            if let snippet = snap.lastSnippet {
                lastSnippet = snippet
            }
        }

        if reason == "ERROR" || (err != nil && !(err?.isEmpty ?? true)) {
            phase = .error
            detail = err.map { TranscriptReader.cleanSnippet($0, maxLength: 95) } ?? "Stopped with error"
        } else if reason == "USER_CANCELED" {
            phase = .idle
            detail = "Canceled"
        } else if !idle {
            // Still waiting on background tasks or subagents — NOT waiting for the user yet
            phase = .running
            detail = "Waiting on background task / subagent…"
        } else {
            phase = .done
            detail = lastSnippet ?? "Finished — waiting for you"
        }

        SessionStore.pruneStaleSessions()

    default:
        break
    }

    // Fetch conversation title on SessionStart, Stop, or if still missing
    var title = existing?.title
    if title == nil || eventName == "SessionStart" || eventName == "Stop" {
        if let fetched = fetchConversationTitle(conversationId: conversationId) {
            title = fetched
        }
    }

    let now = Date()
    let phaseChangedAt: Date
    if let existing, existing.phase == phase {
        phaseChangedAt = existing.phaseChangedAt
    } else {
        phaseChangedAt = now
    }

    let updated = SessionStatus(
        conversationId: conversationId,
        title: title,
        cwd: cwd,
        modelName: modelName,
        phase: phase,
        detail: detail,
        activeTool: activeTool,
        lastUserInput: lastUserInput,
        lastSnippet: lastSnippet,
        transcriptPath: transcriptPath,
        fullyIdle: fullyIdle,
        terminationReason: terminationReason,
        terminalApp: terminalApp,
        itermSessionId: itermSessionId,
        updatedAt: now,
        phaseChangedAt: phaseChangedAt,
        source: "hook"
    )

    try? SessionStore.write(updated)

    appendDebugEventLog(
        "id=\(conversationId.prefix(8)) event=\(eventName) phase=\(phase.rawValue) fullyIdle=\(String(describing: fullyIdle)) reason=\(terminationReason ?? "-")"
    )

    DistributedNotificationCenter.default().postNotificationName(
        AgyStatusPaths.notificationName,
        object: conversationId,
        userInfo: nil,
        deliverImmediately: true
    )
}

run()
