import SwiftData
import SwiftUI

// MARK: - Duplicates

struct DuplicatesView: View {
    @Environment(\.modelContext) private var context
    @Environment(Player.self) private var player
    @Query private var tracks: [Track]
    @State private var groups: [DuplicateGroup] = []
    @State private var keep: [String: UUID] = [:]
    @State private var loaded = false
    @State private var confirmAll = false

    var body: some View {
        List {
            if loaded && groups.isEmpty {
                ContentUnavailableView("No duplicates", systemImage: "checkmark.seal",
                                       description: Text("Every song in your library is one of a kind."))
                    .listRowBackground(Color.clear)
            } else if loaded {
                Section {
                    Text("Songs with the same name, artist and length. The copy with the best sound and most complete info is picked to keep; tap another one to keep it instead. Plays, favourites and playlists move to the copy you keep.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            ForEach(groups) { group in
                Section {
                    ForEach(Array(group.tracks.enumerated()), id: \.element.id) { i, t in
                        Button {
                            Haptics.select()
                            keep[group.id] = t.id
                        } label: {
                            DuplicateRow(track: t, kept: kept(group) == t.id, best: i == 0)
                        }
                        .buttonStyle(.plain)
                    }
                    HStack {
                        Button("Not duplicates") {
                            Haptics.tap()
                            Duplicates.ignore(group)
                            withAnimation { groups.removeAll { $0.id == group.id } }
                        }
                        .foregroundStyle(.secondary)
                        Spacer()
                        Button("Keep 1, remove \(group.tracks.count - 1)", role: .destructive) {
                            resolve([group])
                        }
                    }
                    .buttonStyle(.borderless)
                    .font(.subheadline)
                }
            }
        }
        .themed()
        .navigationTitle("Duplicates")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if groups.count > 1 {
                Button("Clean Up All") { confirmAll = true }
            }
        }
        .confirmationDialog("Remove \(groups.reduce(0) { $0 + $1.tracks.count - 1 }) extra copies?",
                            isPresented: $confirmAll, titleVisibility: .visible) {
            Button("Remove Extra Copies", role: .destructive) { resolve(groups) }
        } message: {
            Text("One copy of each song is kept. The other files are deleted from mucic.")
        }
        .task(id: tracks.count) {
            groups = Duplicates.find(tracks)
            loaded = true
        }
    }

    private func kept(_ group: DuplicateGroup) -> UUID {
        keep[group.id] ?? group.tracks[0].id
    }

    private func resolve(_ chosen: [DuplicateGroup]) {
        Haptics.success()
        for g in chosen {
            let keepID = kept(g)
            guard let k = g.tracks.first(where: { $0.id == keepID }) else { continue }
            Duplicates.merge(keep: k, remove: g.tracks.filter { $0.id != keepID }, context: context, player: player)
        }
        let done = Set(chosen.map(\.id))
        withAnimation { groups.removeAll { done.contains($0.id) } }
    }
}

private struct DuplicateRow: View {
    let track: Track
    let kept: Bool
    let best: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: kept ? "checkmark.circle.fill" : "trash.circle")
                .font(.title2)
                .foregroundStyle(kept ? Theme.accent : Color.secondary)
            ArtworkView(track: track, size: 44, corner: 6)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(track.title).lineLimit(1)
                    if best {
                        Text("BEST")
                            .font(.caption2.bold())
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Theme.accent.opacity(0.2), in: Capsule())
                            .foregroundStyle(Theme.accent)
                    }
                }
                Text(track.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                Text(details).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .opacity(kept ? 1 : 0.6)
        .contentShape(Rectangle())
    }

    private var details: String {
        var parts = [track.fileURL.pathExtension.uppercased()]
        let k = Duplicates.kbps(track)
        if k > 0 { parts.append("\(k) kbps") }
        parts.append(ByteCountFormatter.string(fromByteCount: track.fileSize, countStyle: .file))
        parts.append(track.duration.mmss)
        if track.playCount > 0 { parts.append("\(track.playCount) plays") }
        return parts.joined(separator: " · ")
    }
}

/// A small note at the top of the song list when duplicates turn up.
struct DuplicatesHint: View {
    let count: Int
    let onReview: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "square.on.square")
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(count == 1 ? "1 song has duplicates" : "\(count) songs have duplicates")
                    .font(.subheadline.weight(.semibold))
                Text("Keep the best copy and free up space")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Review", action: onReview)
                .buttonStyle(.borderedProminent)
                .foregroundStyle(Theme.onAccent)
                .controlSize(.small)
            Button(action: onDismiss) {
                Image(systemName: "xmark").font(.caption.bold()).foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
    }
}

// MARK: - Tidy up

struct TidyUpView: View {
    @Environment(\.modelContext) private var context
    @Environment(Player.self) private var player
    @Query private var tracks: [Track]
    @Bindable private var tidy = LibraryTidy.shared
    @State private var confirmOnline = false
    @State private var onlineAll = false

    var body: some View {
        List {
            Section {
                Text("Cleans up messy song info: track numbers and website names in titles, \"Artist - Title\" names, (Official Video) and similar tags, ALL CAPS titles, and albums that are split up because of different artist names. Nothing changes until you tap Apply.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section {
                Button {
                    onlineAll = false
                    confirmOnline = true
                } label: {
                    Label("Look up songs missing album info (\(missingInfo.count))", systemImage: "magnifyingglass")
                }
                .disabled(tidy.isLookingUp || missingInfo.isEmpty)
                Button {
                    onlineAll = true
                    confirmOnline = true
                } label: {
                    Label("Look up all songs (\(tracks.count))", systemImage: "globe")
                }
                .disabled(tidy.isLookingUp || tracks.isEmpty)
                if tidy.isLookingUp || !tidy.lookupStatus.isEmpty {
                    HStack {
                        if tidy.isLookingUp { ProgressView().padding(.trailing, 4) }
                        Text(tidy.lookupStatus).font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        if tidy.isLookingUp {
                            Button("Stop") { tidy.stopLookUp() }.buttonStyle(.borderless)
                        }
                    }
                }
            } header: {
                Text("Fill in albums online")
            } footer: {
                Text("Finds the album, album artist, year, genre, track number and cover for each song in Apple's music catalog, so songs group into proper albums. Only the title, artist and length are sent. About 3 seconds per song, and it keeps going if you leave this screen.")
            }

            if tidy.fixes.isEmpty {
                Section {
                    Label(tidy.isLookingUp ? "Suggestions will show up here" : "Your song info looks tidy",
                          systemImage: tidy.isLookingUp ? "hourglass" : "checkmark.seal")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    ForEach($tidy.fixes) { $fix in
                        Button {
                            Haptics.select()
                            fix.accepted.toggle()
                        } label: {
                            FixRow(fix: fix)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    HStack {
                        Text("\(tidy.fixes.count) suggestions")
                        Spacer()
                        Button(tidy.acceptedCount == tidy.fixes.count ? "Select None" : "Select All") {
                            tidy.setAll(tidy.acceptedCount != tidy.fixes.count)
                        }
                        .font(.caption)
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
        .themed()
        .navigationTitle("Tidy Up Song Info")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if tidy.acceptedCount > 0 {
                Button {
                    Haptics.success()
                    tidy.apply(context: context, player: player)
                } label: {
                    Text("Apply \(tidy.acceptedCount) \(tidy.acceptedCount == 1 ? "Change" : "Changes")")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(Theme.onAccent)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }
        }
        .confirmationDialog(onlineAll ? "Look up all \(tracks.count) songs?" : "Look up \(missingInfo.count) songs?",
                            isPresented: $confirmOnline, titleVisibility: .visible) {
            Button("Start") { tidy.lookUp(onlineAll ? tracks : missingInfo) }
        } message: {
            let n = onlineAll ? tracks.count : missingInfo.count
            Text("This takes about \(max(1, n * 3 / 60)) min. Matches show up below for you to review.")
        }
        .task(id: tracks.count) { tidy.refresh(tracks) }
    }

    private var missingInfo: [Track] {
        tracks.filter { $0.album.isEmpty || $0.artist.isEmpty || $0.year == 0 || $0.artwork == nil }
    }
}

private struct FixRow: View {
    let fix: TagFix

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: fix.accepted ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(fix.accepted ? Theme.accent : Color.secondary)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(fix.track.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if fix.online {
                        Image(systemName: "globe").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                ForEach(fix.changes) { c in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(c.label).font(.caption).foregroundStyle(.secondary).frame(width: 78, alignment: .leading)
                        Text(c.old).font(.caption).strikethrough().foregroundStyle(.tertiary).lineLimit(1)
                        Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.tertiary)
                        Text(c.new).font(.caption).foregroundStyle(Theme.accent).lineLimit(2)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .opacity(fix.accepted ? 1 : 0.55)
    }
}

// MARK: - Expiry

/// Shown at the top of the song list when the app's signature runs out soon.
struct ExpiryHint: View {
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "clock.badge.exclamationmark")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(AppExpiry.remainingText == "expired" ? "mucic's signature has expired"
                     : "mucic expires \(AppExpiry.remainingText)")
                    .font(.subheadline.weight(.semibold))
                Text("Re-sign it with Sideloadly or SideStore to keep it working. Nothing is lost.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
    }
}
