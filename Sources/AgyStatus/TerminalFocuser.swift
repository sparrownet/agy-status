import Foundation
import AppKit
import AgyStatusCore

enum TerminalFocuser {
    private static let focusByUUIDScript = """
    on run argv
        set targetId to item 1 of argv
        tell application "iTerm2"
            activate
            repeat with w in windows
                repeat with t in tabs of w
                    repeat with s in sessions of t
                        if unique ID of s is targetId then
                            select t
                            select s
                            set index of w to 1
                            return "FOUND"
                        end if
                    end repeat
                end repeat
            end repeat
        end tell
        return "NOT_FOUND"
    end run
    """

    private static let focusByNameScript = """
    on run argv
        set needle to item 1 of argv
        tell application "iTerm2"
            activate
            repeat with w in windows
                repeat with t in tabs of w
                    repeat with s in sessions of t
                        try
                            if (name of s contains needle) then
                                select t
                                select s
                                set index of w to 1
                                return "FOUND"
                            end if
                        end try
                    end repeat
                end repeat
            end repeat
        end tell
        return "NOT_FOUND"
    end run
    """

    static func focus(session: SessionStatus, customLabel: String? = nil) {
        let itermUUID = sanitizedUUID(from: session.itermSessionId)

        var candidates: [String] = []
        if let customLabel, let clean = sanitizedSearchNeedle(customLabel) {
            candidates.append(clean)
        }
        if let cwd = session.cwd, !cwd.isEmpty {
            let folder = URL(fileURLWithPath: cwd).lastPathComponent
            if let clean = sanitizedSearchNeedle(folder), !candidates.contains(clean) {
                candidates.append(clean)
            }
        }
        if let clean = sanitizedSearchNeedle(session.displayName), !candidates.contains(clean) {
            candidates.append(clean)
        }

        let searchCandidates = candidates

        DispatchQueue.global(qos: .userInitiated).async {
            // 1. Exact iTerm2 session match by unique ID (windows, tabs, and split panes)
            if let uuid = itermUUID {
                if runStaticAppleScript(focusByUUIDScript, argument: uuid) == "FOUND" {
                    return
                }
            }

            // 2. Fallback: match iTerm2 session name / folder
            for needle in searchCandidates {
                if runStaticAppleScript(focusByNameScript, argument: needle) == "FOUND" {
                    return
                }
            }

            // 3. Fallback: activate iTerm2
            DispatchQueue.main.async {
                if let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.googlecode.iterm2").first {
                    app.activate()
                }
            }
        }
    }

    private static func sanitizedUUID(from raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        // ITERM_SESSION_ID format is typically "w0t1p0:UUID"
        let uuidPart: String
        if let colon = raw.firstIndex(of: ":") {
            uuidPart = String(raw[raw.index(after: colon)...])
        } else {
            uuidPart = raw
        }
        let trimmed = uuidPart.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 128 else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return trimmed
    }

    private static func sanitizedSearchNeedle(_ raw: String) -> String? {
        let cleaned = raw
            .unicodeScalars
            .filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }
            .map { String($0) }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        return String(cleaned.prefix(128))
    }

    @discardableResult
    private static func runStaticAppleScript(_ script: String, argument: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script, "--", argument]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
    }
}
