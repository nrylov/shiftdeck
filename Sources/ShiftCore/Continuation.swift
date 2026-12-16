import Foundation

public enum Continuation {
    public static func prompt(task: String, handoff: String, previousSession: String = "") -> String {
        var sections = [
            "Continue the existing work in this workspace. Review the handoff and confirm it against the current branch and working tree before editing. Preserve existing changes and pick up from the first pending step.",
            "## Next task\n\(task)"
        ]
        if !previousSession.isEmpty { sections.append("## Previous session\n\(previousSession)") }
        if !handoff.isEmpty { sections.append("## Handoff notes\n\(handoff)") }
        return sections.joined(separator: "\n\n")
    }

    public static let template = """
    ## Objective and success criteria

    ## Workspace, branch, and relevant commits

    ## What is complete

    ## Work in progress and decisions to preserve

    ## Verification run and results

    ## First pending step and any blockers
    """

    public static func workspaceHandoff(in path: String) -> URL? {
        let path = (path as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else { return nil }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let candidates = [".turnspan/handoff.md", ".shiftdeck/handoff.md", "HANDOFF.md"]
            .map { folder.appending(path: $0) }
        return candidates.first { url in
            (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }

    public static func readNotes(at url: URL) throws -> String {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 256_000 else { throw DeckError("Choose a handoff document under 256 KB.") }
        return try String(contentsOf: url, encoding: .utf8)
    }
}
