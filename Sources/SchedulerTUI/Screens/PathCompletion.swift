import Foundation

/// Finishes a file's path as it is typed, the way a shell does on Tab.
public enum PathCompletion {
    /// The text with its last part completed as far as the files that start with it agree, or nil
    /// when nothing can be added. A folder that is the only match gets its "/".
    public static func complete(_ text: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        guard let slash = text.lastIndex(of: "/") else {
            // "~" on its own is the home folder.
            return text == "~" ? "~/" : nil
        }
        let shownFolder = String(text[...slash])
        let prefix = String(text[text.index(after: slash)...])
        var folder = shownFolder
        if folder.hasPrefix("~/") { folder = home.path + folder.dropFirst(1) }
        guard folder.hasPrefix("/"), let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return nil }
        // Hidden files only when asked for by name.
        let visible = names.filter { prefix.hasPrefix(".") || !$0.hasPrefix(".") }
        var matches = visible.filter { $0.hasPrefix(prefix) }
        if matches.isEmpty { matches = visible.filter { $0.lowercased().hasPrefix(prefix.lowercased()) } }
        guard var common = matches.first else { return nil }
        for name in matches.dropFirst() { common = String(common.commonPrefix(with: name, options: .caseInsensitive)) }
        var isFolder: ObjCBool = false
        if matches.count == 1, FileManager.default.fileExists(atPath: folder + common, isDirectory: &isFolder), isFolder.boolValue {
            common += "/"
        }
        let completed = shownFolder + common
        return completed != text && common.count >= prefix.count ? completed : nil
    }
}
