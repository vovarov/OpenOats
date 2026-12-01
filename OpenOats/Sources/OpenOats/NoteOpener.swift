import AppKit

/// Opens a Meeting file for editing: in Obsidian when the file is inside an Obsidian vault (a folder above it holds
/// `.obsidian`), else in the default app for Markdown. Avoids whatever claimed `.md` system-wide (e.g. calibre).
enum NoteOpener {
    static func open(_ file: URL) {
        if isInObsidianVault(file), NSWorkspace.shared.urlForApplication(withBundleIdentifier: "md.obsidian") != nil {
            var components = URLComponents()
            components.scheme = "obsidian"
            components.host = "open"
            components.queryItems = [URLQueryItem(name: "path", value: file.resolvingSymlinksInPath().path)]
            if let url = components.url, NSWorkspace.shared.open(url) { return }
        }
        NSWorkspace.shared.open(file)
    }

    static func isInObsidianVault(_ file: URL) -> Bool {
        var folder = file.resolvingSymlinksInPath().deletingLastPathComponent()
        while folder.path != "/" {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".obsidian").path) { return true }
            folder.deleteLastPathComponent()
        }
        return false
    }
}
