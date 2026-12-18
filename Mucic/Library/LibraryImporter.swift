import AVFoundation
import Foundation
import Observation
import SwiftData
import UIKit

/// Copies picked songs (or whole folders) into the app and reads their tags.
@MainActor
@Observable
final class LibraryImporter {
    var isImporting = false
    var status = ""
    var lastResult: String?

    func importItems(_ urls: [URL], into context: ModelContext) {
        guard !isImporting, !urls.isEmpty else { return }
        isImporting = true
        lastResult = nil
        status = "Preparing…"

        Task {
            let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
            defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }

            let files = ImportHelpers.collectAudioFiles(urls)
            let existingTracks = (try? context.fetch(FetchDescriptor<Track>())) ?? []
            var existing = Set(existingTracks.map { "\($0.originalName)|\($0.fileSize)" })
            var added = 0, skipped = 0, failed = 0

            for (i, src) in files.enumerated() {
                status = "Importing \(i + 1) of \(files.count)"
                let size = ImportHelpers.fileSize(src)
                let key = "\(src.lastPathComponent)|\(size)"
                if existing.contains(key) { skipped += 1; continue }

                let id = UUID()
                let name = "\(id.uuidString).\(src.pathExtension.lowercased())"
                let dest = LibraryStore.musicFolder.appending(path: name)
                do {
                    try await ImportHelpers.copy(src, to: dest)
                    let meta = await ImportHelpers.readMetadata(
                        url: dest,
                        fallbackTitle: src.deletingPathExtension().lastPathComponent
                    )
                    context.insert(Track(id: id, fileName: name, originalName: src.lastPathComponent, fileSize: size, meta: meta))
                    existing.insert(key)
                    added += 1
                    if added % 25 == 0 { try? context.save() }
                } catch {
                    try? FileManager.default.removeItem(at: dest)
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

            try? await Task.sleep(for: .seconds(4))
            if !isImporting { lastResult = nil }
        }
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
            } else {
                out.append(url)
            }
        }
        return out.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    static func copy(_ src: URL, to dest: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.copyItem(at: src, to: dest)
        }.value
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
