import AVFoundation
import Foundation
import Observation
import SwiftData
import UIKit

/// Brings songs into the library: from the file picker, "Open in mucic",
/// and files dropped into mucic's folder (Files app or iTunes File Sharing).
@MainActor
@Observable
final class LibraryImporter {
    var isImporting = false
    var status = ""
    var lastResult: String?

    private enum Mode { case copy, move, adopt }
    /// Songs opened in mucic while another import was running.
    @ObservationIgnored private var pending: [URL] = []

    /// Songs or folders picked in the Files app, or opened from another app.
    func importItems(_ urls: [URL], into context: ModelContext) {
        guard !urls.isEmpty else { return }
        if isImporting {
            pending += urls
            return
        }
        run(context: context, quietIfNothing: false) {
            let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
            let files = ImportHelpers.collectAudioFiles(urls).map { ($0, Mode.copy) }
            return (files, { scoped.forEach { $0.stopAccessingSecurityScopedResource() } })
        }
    }

    /// Picks up audio files dropped into mucic's Documents folder, and any
    /// file in the Music folder the library doesn't know about.
    func scanForNewFiles(context: ModelContext) {
        run(context: context, quietIfNothing: true) {
            let fm = FileManager.default
            let docs = URL.documentsDirectory
            var files: [(URL, Mode)] = []

            // Dropped into the top level of "On My iPhone › mucic" (or any folder there).
            if let items = try? fm.contentsOfDirectory(at: docs, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                let outside = items.filter { $0.lastPathComponent != LibraryStore.musicFolder.lastPathComponent }
                files += ImportHelpers.collectAudioFiles(outside).map { ($0, Mode.move) }
            }

            // Orphans inside Music (e.g. after a database reset).
            let known = Set(((try? context.fetch(FetchDescriptor<Track>())) ?? []).map(\.fileName))
            if let items = try? fm.contentsOfDirectory(at: LibraryStore.musicFolder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                files += items
                    .filter { ImportHelpers.audioExtensions.contains($0.pathExtension.lowercased()) && !known.contains($0.lastPathComponent) }
                    .map { ($0, Mode.adopt) }
            }
            return (files, {})
        }
    }

    /// Starts on songs that were opened while another import ran.
    @discardableResult
    private func importPending(into context: ModelContext) -> Bool {
        guard !pending.isEmpty else { return false }
        let next = pending
        pending = []
        importItems(next, into: context)
        return true
    }

    private func run(context: ModelContext, quietIfNothing: Bool,
                     collect: @escaping () -> ([(URL, Mode)], () -> Void)) {
        guard !isImporting else { return }
        isImporting = true
        lastResult = nil
        status = "Looking for songs…"

        Task {
            let (files, cleanup) = collect()
            defer { cleanup() }

            if files.isEmpty && quietIfNothing {
                isImporting = false
                importPending(into: context)
                return
            }

            let existingTracks = (try? context.fetch(FetchDescriptor<Track>())) ?? []
            var existing = Set(existingTracks.map { "\($0.originalName)|\($0.fileSize)" })
            var added = 0, skipped = 0, failed = 0

            for (i, item) in files.enumerated() {
                let (src, mode) = item
                status = "Importing \(i + 1) of \(files.count)"
                let size = ImportHelpers.fileSize(src)
                let key = "\(src.lastPathComponent)|\(size)"
                if mode != .adopt && existing.contains(key) {
                    skipped += 1
                    // A dropped-in file that is already in the library would be
                    // found again on every launch; the library has its copy.
                    if mode == .move { try? FileManager.default.removeItem(at: src) }
                    continue
                }

                let id = UUID()
                let name = mode == .adopt ? src.lastPathComponent : "\(id.uuidString).\(src.pathExtension.lowercased())"
                let dest = LibraryStore.musicFolder.appending(path: name)
                do {
                    switch mode {
                    case .copy: try await ImportHelpers.transfer(src, to: dest, move: false)
                    case .move: try await ImportHelpers.transfer(src, to: dest, move: true)
                    case .adopt: break
                    }
                    var meta = await ImportHelpers.readMetadata(
                        url: dest,
                        fallbackTitle: src.deletingPathExtension().lastPathComponent
                    )
                    if let lrc = ImportHelpers.sidecarLyrics(for: src) { meta.lyrics = lrc }
                    context.insert(Track(id: id, fileName: name, originalName: src.lastPathComponent, fileSize: size, meta: meta))
                    existing.insert(key)
                    added += 1
                    if added % 25 == 0 { try? context.save() }
                } catch {
                    if mode != .adopt { try? FileManager.default.removeItem(at: dest) }
                    failed += 1
                }
            }
            try? context.save()

            var parts = ["Added \(added) song\(added == 1 ? "" : "s")"]
            if skipped > 0 { parts.append("\(skipped) already in library") }
            if failed > 0 { parts.append("\(failed) failed") }
            if files.isEmpty { parts = ["No audio files found"] }
            lastResult = parts.joined(separator: " · ")
            isImporting = false
            if added > 0 { Haptics.success() }
            if importPending(into: context) { return }

            try? await Task.sleep(for: .seconds(4))
            if !isImporting { lastResult = nil }
        }
    }
}

@MainActor
enum LibraryActions {
    /// Removes songs from the library and deletes their files.
    static func delete(_ tracks: [Track], context: ModelContext, player: Player) {
        let ids = Set(tracks.map(\.id))
        player.forget(ids)
        LibraryTidy.shared.forget(ids)
        for t in tracks {
            try? FileManager.default.removeItem(at: t.fileURL)
            context.delete(t)
        }
        try? context.save()
    }

    /// Songs whose file was deleted or moved away in the Files app can't
    /// play any more: take them out of the library. Returns how many.
    @discardableResult
    static func removeMissing(context: ModelContext, player: Player) -> Int {
        let fm = FileManager.default
        guard fm.fileExists(atPath: LibraryStore.musicFolder.path) else { return 0 }
        let tracks = (try? context.fetch(FetchDescriptor<Track>())) ?? []
        let gone = tracks.filter { !fm.fileExists(atPath: $0.fileURL.path) }
        guard !gone.isEmpty else { return 0 }
        delete(gone, context: context, player: player)
        return gone.count
    }
}

enum ImportHelpers {
    static let audioExtensions: Set<String> = [
        "mp3", "m4a", "m4b", "aac", "wav", "aif", "aiff", "aifc", "caf", "flac", "alac", "mp4",
    ]

    static func collectAudioFiles(_ urls: [URL]) -> [URL] {
        var out: [URL] = []
        let fm = FileManager.default
        for url in urls {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                guard let en = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey],
                                             options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
                while let file = en.nextObject() as? URL {
                    if audioExtensions.contains(file.pathExtension.lowercased()) { out.append(file) }
                }
            } else if audioExtensions.contains(url.pathExtension.lowercased()) || url.pathExtension.isEmpty {
                out.append(url)
            }
        }
        return out.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    static func transfer(_ src: URL, to dest: URL, move: Bool) async throws {
        try await Task.detached(priority: .userInitiated) {
            if move {
                try FileManager.default.moveItem(at: src, to: dest)
            } else {
                try FileManager.default.copyItem(at: src, to: dest)
            }
        }.value
    }

    /// A "Song.lrc" next to "Song.mp3".
    static func sidecarLyrics(for audio: URL) -> String? {
        let lrc = audio.deletingPathExtension().appendingPathExtension("lrc")
        guard let text = try? String(contentsOf: lrc, encoding: .utf8) else { return nil }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    static func readMetadata(url: URL, fallbackTitle: String) async -> TrackMetadata {
        var m = TrackMetadata(title: fallbackTitle)
        let asset = AVURLAsset(url: url)

        if let d = try? await asset.load(.duration), d.seconds.isFinite { m.duration = d.seconds }

        var items: [AVMetadataItem] = (try? await asset.load(.commonMetadata)) ?? []
        if let formats = try? await asset.load(.availableMetadataFormats) {
            for f in formats { items += (try? await asset.loadMetadata(for: f)) ?? [] }
        }

        for item in items {
            guard let id = item.identifier else { continue }
            switch id {
            case .commonIdentifierTitle, .id3MetadataTitleDescription, .iTunesMetadataSongName:
                if let s = await string(item) { m.title = s }
            case .commonIdentifierArtist, .id3MetadataLeadPerformer, .iTunesMetadataArtist:
                if let s = await string(item) { m.artist = s }
            case .commonIdentifierAlbumName, .id3MetadataAlbumTitle, .iTunesMetadataAlbum:
                if let s = await string(item) { m.album = s }
            case .id3MetadataBand, .iTunesMetadataAlbumArtist:
                if let s = await string(item) { m.albumArtist = s }
            case .id3MetadataContentType, .iTunesMetadataUserGenre:
                if let s = await string(item) { m.genre = cleanGenre(s) }
            case .id3MetadataTrackNumber, .iTunesMetadataTrackNumber:
                if let n = await number(item), n > 0 { m.trackNumber = n }
            case .id3MetadataPartOfASet, .iTunesMetadataDiscNumber:
                if let n = await number(item), n > 0 { m.discNumber = n }
            case .id3MetadataYear, .id3MetadataRecordingTime, .iTunesMetadataReleaseDate, .commonIdentifierCreationDate:
                if let s = await string(item), let y = Int(s.prefix(4)), y > 0 { m.year = y }
            case .id3MetadataUnsynchronizedLyric, .iTunesMetadataLyrics:
                if m.lyrics == nil, let s = await string(item) { m.lyrics = s }
            case .commonIdentifierArtwork, .id3MetadataAttachedPicture, .iTunesMetadataCoverArt:
                if m.artwork == nil, let data = try? await item.load(.dataValue) {
                    m.artwork = downscale(data)
                }
            default:
                break
            }
        }
        return m
    }

    private static func string(_ item: AVMetadataItem) async -> String? {
        guard let s = try? await item.load(.stringValue) else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// Track/disc numbers come as "3/12" (ID3), a number, or 8 bytes (iTunes).
    private static func number(_ item: AVMetadataItem) async -> Int? {
        if let s = await string(item), let n = Int(s.split(separator: "/").first ?? "") { return n }
        if let n = try? await item.load(.numberValue) { return n.intValue }
        if let d = try? await item.load(.dataValue), d.count >= 4 {
            let b = [UInt8](d)
            return Int(b[2]) << 8 | Int(b[3])
        }
        return nil
    }

    private static func cleanGenre(_ s: String) -> String {
        // ID3v1 numeric genres like "(17)" carry no readable name.
        if s.hasPrefix("("), s.hasSuffix(")"), Int(s.dropFirst().dropLast()) != nil { return "" }
        return s
    }

    /// Keeps artwork small: 800 px on the long side, JPEG.
    static func downscale(_ data: Data) -> Data? {
        guard let img = UIImage(data: data) else { return nil }
        let size = img.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, 800 / max(size.width, size.height))
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let out = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            img.draw(in: CGRect(origin: .zero, size: target))
        }
        return out.jpegData(compressionQuality: 0.85)
    }
}
