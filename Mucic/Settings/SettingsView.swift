import SwiftData
import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(LibraryImporter.self) private var importer
    @Environment(Player.self) private var player
    @Query private var tracks: [Track]
    @Bindable private var settings = AppSettings.shared
    private let lookup = OnlineLookup.shared

    var body: some View {
        NavigationStack {
            Form {
                Section("Accent colour") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 14) {
                        ForEach(AccentChoice.allCases) { choice in
                            Button {
                                Haptics.select()
                                settings.accent = choice
                            } label: {
                                VStack(spacing: 6) {
                                    Circle()
                                        .fill(choice.color)
                                        .frame(width: 40, height: 40)
                                        .overlay {
                                            if settings.accent == choice {
                                                Image(systemName: "checkmark").font(.headline).foregroundStyle(.black)
                                            }
                                        }
                                        .shadow(color: choice.color.opacity(settings.accent == choice ? 0.7 : 0), radius: 8)
                                    Text(choice.label).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 6)
                }

                Section {
                    Picker("Background", selection: $settings.background) {
                        ForEach(BackgroundChoice.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Colours from album art", isOn: $settings.artColors)
                    Picker("Visualizer", selection: $settings.visualizer) {
                        ForEach(VisualizerStyle.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Haptics", isOn: $settings.haptics)
                } header: {
                    Text("Look and feel")
                } footer: {
                    Text("Album-art colours tint Now Playing to match each song. Tap the artwork in Now Playing for ambient mode.")
                }

                Section {
                    NavigationLink {
                        EqualizerView()
                    } label: {
                        LabeledContent("Equalizer", value: settings.eqEnabled ? settings.eqPreset : "Off")
                    }
                    Toggle("Gapless playback", isOn: $settings.gapless)
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("Crossfade", value: settings.crossfade == 0 ? "Off" : "\(Int(settings.crossfade)) s")
                        Slider(value: $settings.crossfade, in: 0...12, step: 1)
                    }
                    if settings.crossfade > 0 {
                        Toggle("Keep albums gapless", isOn: $settings.crossfadeSkipAlbums)
                    }
                    Toggle("Volume normalization", isOn: $settings.normalize)
                        .onChange(of: settings.normalize) { _, _ in player.applyGain() }
                } header: {
                    Text("Sound")
                } footer: {
                    Text("Gapless removes the silence between songs. Crossfade blends each song into the next; \"Keep albums gapless\" skips it between consecutive album tracks. Normalization measures each song once and turns loud ones down, so the volume stays even.")
                }

                Section {
                    Toggle("Find missing artwork and lyrics", isOn: $settings.onlineLookup)
                    Button {
                        lookup.findAllMissingArtwork(in: tracks)
                    } label: {
                        HStack {
                            Text("Find all missing artwork now")
                            Spacer()
                            if lookup.isBatchRunning { ProgressView() }
                        }
                    }
                    .disabled(lookup.isBatchRunning)
                    if !lookup.batchStatus.isEmpty {
                        Text(lookup.batchStatus).font(.footnote).foregroundStyle(.secondary)
                    }
                    Button {
                        lookup.findAllMissingLyrics(in: tracks)
                    } label: {
                        HStack {
                            Text("Find all missing lyrics now")
                            Spacer()
                            if lookup.isLyricsBatchRunning { ProgressView() }
                        }
                    }
                    .disabled(lookup.isLyricsBatchRunning)
                    if !lookup.lyricsBatchStatus.isEmpty {
                        Text(lookup.lyricsBatchStatus).font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Online")
                } footer: {
                    Text("Lyrics are looked up automatically when a song plays (and for the next song in the queue). Only the song title, artist, album and length are sent to lrclib.net (lyrics) and Apple's iTunes Search (artwork). Nothing else leaves your phone.")
                }

                Section {
                    Button {
                        importer.scanForNewFiles(context: context)
                    } label: {
                        HStack {
                            Text("Check for new files")
                            Spacer()
                            if importer.isImporting { ProgressView() }
                        }
                    }
                    .disabled(importer.isImporting)
                    if let r = importer.lastResult {
                        Text(r).font(.footnote).foregroundStyle(.secondary)
                    }
                    Toggle("Show Albums & Artists", isOn: $settings.showGroups)
                    NavigationLink {
                        DuplicatesView()
                    } label: {
                        Label("Find Duplicates", systemImage: "square.on.square")
                    }
                    NavigationLink {
                        TidyUpView()
                    } label: {
                        Label("Tidy Up Song Info", systemImage: "wand.and.stars")
                    }
                    LabeledContent("Songs", value: "\(tracks.count)")
                    LabeledContent("Storage used", value: storageText)
                } header: {
                    Text("Library")
                } footer: {
                    Text("From your computer: Library › + › Wi-Fi Transfer, then open the address it shows in a browser. Or with a cable: iTunes › your iPhone › File Sharing › mucic. Files dropped into Files › On My iPhone › mucic are picked up too.")
                }

                if let info = AppExpiry.info {
                    Section {
                        LabeledContent("Expires") {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(AppExpiry.remainingText)
                                    .foregroundStyle(AppExpiry.isSoon ? Color.orange : Color.secondary)
                                Text(info.expires.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                        Toggle("Remind me before it expires", isOn: $settings.expiryReminders)
                            .onChange(of: settings.expiryReminders) { _, _ in
                                Task { await AppExpiry.scheduleReminders() }
                            }
                    } header: {
                        Text("App signature")
                    } footer: {
                        Text("Apps installed with a free Apple ID stop opening after 7 days. Re-sign mucic with Sideloadly (or let SideStore refresh it) before then. Your songs, playlists and stats are kept. Reminders come a day and 3 hours before.")
                    }
                }

                Section("About") {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                    Link("mucic on GitHub", destination: URL(string: "https://github.com/itsmeabhishekn/mucic")!)
                }
            }
            .themed()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var storageText: String {
        let bytes = tracks.reduce(Int64(0)) { $0 + $1.fileSize }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

struct EqualizerView: View {
    @Environment(Player.self) private var player
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                Toggle("Equalizer", isOn: $settings.eqEnabled)
                    .onChange(of: settings.eqEnabled) { _, _ in player.applyEQ() }
                Picker("Preset", selection: Binding(
                    get: { settings.eqPreset },
                    set: { name in
                        settings.eqPreset = name
                        if let p = EQPreset.all.first(where: { $0.name == name }) {
                            settings.eqGains = p.gains
                            settings.eqEnabled = true
                            player.applyEQ()
                        }
                    }
                )) {
                    ForEach(EQPreset.all) { Text($0.name).tag($0.name) }
                    if settings.eqPreset == "Custom" { Text("Custom").tag("Custom") }
                }
            }

            Section {
                ForEach(0..<EQPreset.frequencies.count, id: \.self) { i in
                    HStack(spacing: 12) {
                        Text(freqLabel(EQPreset.frequencies[i]))
                            .font(.caption.monospacedDigit())
                            .frame(width: 44, alignment: .leading)
                        Slider(value: Binding(
                            get: { Double(settings.eqGains[i]) },
                            set: { v in
                                var g = settings.eqGains
                                g[i] = Float((v * 2).rounded() / 2)
                                settings.eqGains = g
                                settings.eqPreset = "Custom"
                                settings.eqEnabled = true
                                player.applyEQ()
                            }
                        ), in: -12...12)
                        Text(String(format: "%+.1f", settings.eqGains[i]))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 40, alignment: .trailing)
                    }
                }
            } header: {
                Text("Bands (dB)")
            } footer: {
                Text("Low frequencies (bass) at the top, high (treble) at the bottom.")
            }

            Section {
                Button("Reset to Flat", role: .destructive) {
                    settings.eqGains = Array(repeating: 0, count: EQPreset.frequencies.count)
                    settings.eqPreset = "Flat"
                    player.applyEQ()
                }
            }
        }
        .themed()
        .navigationTitle("Equalizer")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(false)
    }

    private func freqLabel(_ f: Float) -> String {
        f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))"
    }
}
