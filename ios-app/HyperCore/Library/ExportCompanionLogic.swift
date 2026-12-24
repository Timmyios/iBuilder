import Foundation

/// The files an export « Sans RomFS.img » / « Sans les shaders » leaves beside its IPA, in `Exports/<game>/`: `RomFS.img` and
/// `<TITLEID>.shaders.tar`. Deleting the IPA takes them with it (a new export writes them again), unless another IPA still in
/// `Exports/` was exported to the same folder and asks for them.
///
/// A shader pack goes only when the IPA export wrote it: the export notes each file it writes (name, size, modification time) in
/// the folder's `.ipa-export.tsv`, and a pack that is not there as noted (shared from the game page, « Partager le pack de shaders »,
/// and saved in that folder, or replaced since) is the user's and stays.
enum ExportCompanionLogic {
    /// `Exports/<this>/`: the game's name made safe for a folder name, else its title id.
    static func folderName(name: String, titleId: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?*\"<>|").union(.controlCharacters).union(.newlines)
        let cleaned = name.unicodeScalars.map { bad.contains($0) ? "-" : String($0) }.joined()
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        return cleaned.isEmpty ? titleId.uppercased() : String(cleaned.prefix(80))
    }

    static let romfsName = "RomFS.img"
    static let recordName = ".ipa-export.tsv"
    static func packName(titleId: String) -> String { "\(titleId.uppercased()).shaders.tar" }
    static func companionZipName(name: String, titleId: String) -> String {
        "\(folderName(name: name, titleId: titleId))-SplitData.zip"
    }

    /// Bundles the split companion files (`RomFS.img` and/or `<TITLEID>.shaders.tar`) plus a short README
    /// into a single `.zip` archive in `outputDirectory` using hardlinks (no pre-zip duplication) and
    /// Foundation's `NSFileCoordinator` `.forUploading`.
    static func createCompanionZip(gameName: String, titleId: String, files: [URL], in outputDirectory: URL) throws -> URL {
        let fm = FileManager.default
        let existing = files.filter { fm.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else {
            throw NSError(domain: "ExportCompanionLogic", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "No split companion files found to archive."
            ])
        }
        let base = folderName(name: gameName, titleId: titleId)
        let stageRoot = fm.temporaryDirectory.appendingPathComponent(".splitzip-\(UUID().uuidString)", isDirectory: true)
        let stageDir = stageRoot.appendingPathComponent("\(base)-SplitData", isDirectory: true)
        try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stageRoot) }

        var includedNames: [String] = []
        for src in existing {
            let dst = stageDir.appendingPathComponent(src.lastPathComponent)
            do {
                try fm.linkItem(at: src, to: dst)
            } catch {
                try fm.copyItem(at: src, to: dst)
            }
            includedNames.append(src.lastPathComponent)
        }
        let readme = """
        \(gameName) (\(titleId.uppercased())) — Split IPA Companion Data
        ================================================================
        Included files:
        \(includedNames.map { "- \($0)" }.joined(separator: "\n"))

        How to use:
        1. Sideload the small .ipa (SideStore, AltStore, FlareStore, or LiveContainer).
        2. Unzip this archive in the iOS Files app.
        3. Open the exported game app and use its Import buttons to import RomFS.img and/or the .shaders.tar pack.
        """
        try readme.write(to: stageDir.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)

        let destZip = outputDirectory.appendingPathComponent(companionZipName(name: gameName, titleId: titleId))
        let coordinator = NSFileCoordinator()
        var coordError: NSError?
        var copyError: Error?
        coordinator.coordinate(readingItemAt: stageDir, options: .forUploading, error: &coordError) { zippedURL in
            do {
                if fm.fileExists(atPath: destZip.path) { try fm.removeItem(at: destZip) }
                try fm.copyItem(at: zippedURL, to: destZip)
            } catch {
                copyError = error
            }
        }
        if let err = coordError ?? copyError { throw err }
        return destZip
    }

    /// What a killed export left in `Exports/` (`folder` nil) or in one of its game folders: files it was still writing, never shown as an export. The core writes each file
    /// under `<name>.part` first, in folders of its own (`.export-<pid>-<n>`, `.aoc-<pid>-<n>`).
    static func isKilledExportLeftover(_ name: String, inGameFolder: Bool) -> Bool {
        if inGameFolder { return name.hasPrefix(".RomFS.img.new") || name.hasSuffix(".shaders.tar.part") }
        return name.hasPrefix(".export-") || name.hasPrefix(".aoc-") || name.hasSuffix(".ipa.part")
    }

    /// A file as the export left it.
    struct Stamp: Equatable {
        let size: Int64
        /// modification time, milliseconds since 1970
        let mtimeMs: Int64
    }

    /// `name<TAB>size<TAB>mtimeMs` rows of `.ipa-export.tsv`; a malformed row is skipped.
    static func parseRecord(_ text: String) -> [String: Stamp] {
        var out: [String: Stamp] = [:]
        for line in text.split(separator: "\n") {
            let p = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard p.count == 3, !p[0].isEmpty, !p[0].contains("/"), let s = Int64(p[1]), let m = Int64(p[2]) else { continue }
            out[String(p[0])] = Stamp(size: s, mtimeMs: m)
        }
        return out
    }

    static func formatRecord(_ record: [String: Stamp]) -> String {
        record.keys.sorted().map { "\($0)\t\(record[$0]!.size)\t\(record[$0]!.mtimeMs)\n" }.joined()
    }

    /// The folder and file names (relative to `Exports/`) that go with the IPA whose manifest is `manifest`. `others` are the manifests
    /// of the IPAs that stay; `stamp` says how a file is now (nil: not there); `recorded` reads a folder's `.ipa-export.tsv`.
    /// - RomFS.img: the IPA left it out (`romfs absent`), and no other IPA of the folder does.
    /// - the pack: the IPA left its shaders out (`shaders absent`), the export wrote this very file (as recorded), and no other IPA of the
    ///   same game in the folder left its shaders out.
    /// An IPA this app did not write (no title id) has none.
    static func companions(of manifest: [String: String]?, others: [[String: String]?],
                           stamp: (String) -> Stamp?, recorded: (String) -> [String: Stamp]) -> [String] {
        guard let m = manifest, let tid = m["title_id"], !tid.isEmpty else { return [] }
        let folder = folderName(name: m["name"] ?? "", titleId: tid)
        let sharing = others.compactMap { o -> [String: String]? in
            guard let o, let otid = o["title_id"], !otid.isEmpty else { return nil }
            return folderName(name: o["name"] ?? "", titleId: otid) == folder ? o : nil
        }
        var out: [String] = []
        if m["romfs"] == "absent", stamp("\(folder)/\(romfsName)") != nil, !sharing.contains(where: { $0["romfs"] == "absent" }) {
            out.append("\(folder)/\(romfsName)")
        }
        let pack = packName(titleId: tid)
        if m["shaders"] == "absent", let now = stamp("\(folder)/\(pack)"), recorded(folder)[pack] == now,
           !sharing.contains(where: { $0["shaders"] == "absent" && $0["title_id"]?.uppercased() == tid.uppercased() }) {
            out.append("\(folder)/\(pack)")
        }
        return out
    }
}
