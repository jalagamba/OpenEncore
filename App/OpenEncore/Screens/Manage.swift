import PhotosUI
import SwiftUI
import OpenEncoreAudio
import OpenEncoreCore

struct SettingsScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var usage: StorageUsage?
    @State private var showImport = false
    @State private var clearing = false

    var body: some View {
        @Bindable var settings = app.settings
        List {
            Group {
                Section {
                    NavigationLink(value: Route.appearance(.main)) {
                        Label { LabeledContent("Appearance", value: Theme.all.first { $0.look.matches(settings.look) }?.name ?? "Custom") } icon: { Image(systemName: "paintpalette.fill").foregroundStyle(.tint) }
                    }
                } footer: { Text("Themes, colors, fonts, backgrounds, the player, Home and the app icon.") }

                Section {
                    NavigationLink(value: Route.playback) {
                        Label { LabeledContent("Sound and Playback", value: settings.crossfade > 0 ? settings.playback.fade.name : "") } icon: { Image(systemName: "waveform").foregroundStyle(.tint) }
                    }
                } footer: { Text("Fades, equalizer, speed, rooms, and what happens when the music runs out.") }

                Section {
                    Button("Import Files or Folders", systemImage: "folder.badge.plus") { showImport = true }
                    Button("Import from the OpenEncore Folder", systemImage: "iphone") { app.importer.importSharedFolder() }
                    Toggle("Make a playlist from each folder", isOn: $settings.folderPlaylists)
                    NavigationLink(value: Route.duplicates) { Text("Find Duplicates") }
                } header: { Text("Import") } footer: { Text("The OpenEncore folder is in Files under On My iPhone. You can also fill it from a Mac in Finder. Importing makes a copy; your originals aren't changed.") }

                if let usage {
                    Section("Storage") {
                        LabeledContent("Music", value: usage.importedBytes.bytes)
                        LabeledContent("Covers", value: usage.artworkBytes.bytes)
                    }
                }

                Section { Button("Clear Listening History", role: .destructive) { clearing = true } } footer: {
                    Text("OpenEncore \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") keeps everything on this iPhone and never uses the internet: no account, no analytics.")
                }
            }
            .listRowBackground(CardFill())
        }
        .scrollContentBackground(.hidden).background { Backdrop(0.4) }
        .navigationTitle("Settings")
        .modifier(ImportPicker(isPresented: $showImport))
        .confirmationDialog("Clear listening history?", isPresented: $clearing, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { library.edit { try $0.clearHistory() } }
        } message: { Text("Recently played, mixes and recommendations start over.") }
        .task(id: library.revision) { usage = try? await library.read { try $0.storageUsage() } }
    }
}

/// Everything about how music sounds and moves from song to song.
struct PlaybackScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player

    var body: some View {
        @Bindable var settings = app.settings
        let playback = settings.playback
        List {
            Group {
                Section {
                    NavigationLink { EqualizerScreen() } label: { LabeledContent("Equalizer", value: settings.equalizerOn ? EqualizerPreset.all.first { $0.gains == settings.equalizerGains }?.name ?? "Custom" : "Off") }
                }
                Section {
                    CrossfadeControl()
                    ForEach(FadeStyle.allCases) { style in
                        let chosen = settings.crossfade > 0 && playback.fade == style
                        // Choosing one is enough to turn crossfade on.
                        Button {
                            settings.playback.fade = style
                            if settings.crossfade == 0 { settings.crossfade = 6 }
                        } label: {
                            HStack(spacing: 14) {
                                FadeCurve(style: style).frame(width: 58, height: 34)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(style.name)
                                    Text(style.detail).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                if chosen { Image(systemName: "checkmark").foregroundStyle(.tint) }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain).accessibilityElement(children: .combine).accessibilityAddTraits(chosen ? .isSelected : [])
                    }
                    if settings.crossfade > 0 { Toggle("Keep albums gapless", isOn: $settings.playback.gaplessAlbums) }
                    Toggle("Skip silence between songs", isOn: $settings.playback.skipsSilence)
                } header: { Text("Between songs") } footer: {
                    Text(settings.crossfade == 0 ? "Songs play back to back without a gap. Choose a fade to blend them instead." : "With gapless albums, only songs from different albums fade into each other.")
                }
                Section {
                    Picker("Soft pause and skip", selection: $settings.playback.softness) { ForEach(Playback.Softness.allCases) { Text($0.name).tag($0) } }
                } footer: { Text("Fades the music out and in when you pause, play or skip.") }
                Section {
                    VStack(alignment: .leading) {
                        LabeledContent("Speed", value: playback.speed == 1 ? "Normal" : "\(playback.speed.formatted(.number.precision(.fractionLength(0...2))))×")
                        Slider(value: $settings.playback.speed, in: Playback.speeds, step: 0.05) { Text("Speed") }.accessibilityValue("\(playback.speed.formatted()) times")
                    }
                    Toggle("Keep the pitch", isOn: $settings.playback.keepsPitch)
                    if playback.speed != 1 { Button("Back to Normal Speed") { withAnimation { settings.playback.speed = 1 } } }
                } header: { Text("Speed") } footer: { Text("Without keeping the pitch, slower songs sound deeper and faster ones higher, like a record at the wrong speed.") }
                Section {
                    Picker("Room", selection: $settings.playback.room) { ForEach(Room.allCases) { Text($0.name).tag($0) } }
                    if playback.room != .none {
                        VStack(alignment: .leading) {
                            LabeledContent("Amount", value: "\(Int((playback.roomAmount * 100).rounded()))%")
                            Slider(value: $settings.playback.roomAmount, in: 0.05...1) { Text("Amount") }
                        }
                    }
                } header: { Text("Room") } footer: { Text("Adds the echo of a real space around the music.") }
                Section {
                    Toggle("Keep playing", isOn: $settings.playback.keepsPlaying)
                } header: { Text("When the queue ends") } footer: { Text("Carries on with more songs picked from your library.") }
                Section("Sleep timer") {
                    Picker("Fade out over", selection: $settings.playback.sleepFade) { ForEach(Playback.SleepFade.allCases) { Text($0.name).tag($0) } }
                }
                Section { Button("Reset Sound and Playback", role: .destructive) { withAnimation { (settings.playback, settings.crossfade, settings.equalizerOn) = (Playback(), 0, false) } } }
            }
            .listRowBackground(CardFill())
        }
        .animation(.default, value: settings.crossfade > 0).animation(.default, value: playback.room)
        .scrollContentBackground(.hidden).background { Backdrop(0.4) }
        .navigationTitle("Sound and Playback").navigationBarTitleDisplayMode(.inline)
        .onChange(of: settings.playback) { player.applySound() }
        .onChange(of: settings.crossfade) { player.applySound() }
        .onChange(of: settings.equalizerOn) { player.applySound() }
    }
}

/// The two songs' volumes through a fade: the one leaving, and the one arriving.
struct FadeCurve: View {
    let style: FadeStyle
    var body: some View {
        Canvas { context, size in
            func area(_ volume: (Float) -> Float) -> Path {
                Path { p in
                    p.move(to: CGPoint(x: 0, y: size.height))
                    for i in 0...40 { p.addLine(to: CGPoint(x: size.width * Double(i) / 40, y: size.height * (1 - 0.94 * Double(volume(Float(i) / 40))))) }
                    p.addLine(to: CGPoint(x: size.width, y: size.height))
                    p.closeSubpath()
                }
            }
            context.fill(area { style.gains($0).out }, with: .style(.primary.opacity(0.3)))
            if style == .echo {
                for i in 0..<4 {
                    let height = size.height * 0.5 * pow(0.68, Double(i))
                    context.fill(Path(roundedRect: CGRect(x: size.width * (0.42 + Double(i) * 0.13), y: size.height - height, width: 3, height: height), cornerRadius: 1.5), with: .style(.primary.opacity(0.55)))
                }
            }
            context.fill(area { style.gains($0).in }, with: .style(.tint.opacity(0.65)))
        }
        .background(.primary.opacity(0.06)).clipShape(.rect(cornerRadius: 7, style: .continuous))
        .accessibilityHidden(true)
    }
}

struct CrossfadeControl: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    var body: some View {
        @Bindable var settings = app.settings
        VStack(alignment: .leading) {
            LabeledContent("Crossfade", value: settings.crossfade == 0 ? "Off (gapless)" : "\(Int(settings.crossfade)) s")
            Slider(value: $settings.crossfade, in: 0...12, step: 1) { Text("Crossfade") } onEditingChanged: { if !$0 { player.applySound() } }
        }
    }
}

struct EqualizerScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    private let labels = ["32", "64", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]

    var body: some View {
        @Bindable var settings = app.settings
        List {
            Section {
                Toggle("Equalizer", isOn: $settings.equalizerOn)
                HStack(spacing: 0) {
                    ForEach(0..<10) { i in
                        VStack(spacing: 8) {
                            BandSlider(value: $settings.equalizerGains[i], label: labels[i])
                            Text(labels[i]).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 220).padding(.vertical, 8).opacity(settings.equalizerOn ? 1 : 0.4).disabled(!settings.equalizerOn).dynamicTypeSize(...DynamicTypeSize.xLarge)
            }
            Section("Presets") {
                ForEach(EqualizerPreset.all) { p in
                    Button { withAnimation(.snappy) { settings.equalizerGains = p.gains; settings.equalizerOn = true } } label: {
                        HStack { Text(p.name); Spacer(); if settings.equalizerGains == p.gains { Image(systemName: "checkmark").foregroundStyle(.tint) } }
                    }
                    .foregroundStyle(.primary)
                }
            }
        }
        .scrollContentBackground(.hidden).background { Backdrop(0.4) }
        .navigationTitle("Equalizer").navigationBarTitleDisplayMode(.inline)
        .onChange(of: settings.equalizerGains) { player.applySound() }
        .onChange(of: settings.equalizerOn) { player.applySound() }
    }
}

/// A vertical slider from -12 to +12 dB.
struct BandSlider: View {
    @Binding var value: Float
    let label: String
    var body: some View {
        GeometryReader { g in
            let y = g.size.height * CGFloat(1 - (value + 12) / 24)
            ZStack(alignment: .top) {
                Capsule().fill(.primary.opacity(0.12)).frame(width: 5).frame(maxWidth: .infinity)
                Capsule().fill(.tint).frame(width: 5, height: abs(y - g.size.height / 2)).offset(y: min(y, g.size.height / 2)).frame(maxWidth: .infinity)
                Circle().fill(.white).frame(width: 20, height: 20).shadow(radius: 3).offset(y: y - 10).frame(maxWidth: .infinity)
            }
            .contentShape(.rect)
            .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { value = (Float(1 - min(max($0.location.y / g.size.height, 0), 1)) * 24 - 12).rounded() })
        }
        .sensoryFeedback(.selection, trigger: value)
        .accessibilityElement().accessibilityLabel("\(label) hertz").accessibilityValue("\(Int(value)) decibels")
        .accessibilityAdjustableAction { value = min(max(value + ($0 == .increment ? 1 : -1), -12), 12) }
    }
}

struct ImportSheet: View {
    @Environment(Importer.self) private var importer
    var body: some View {
        NavigationStack {
            List {
                if let r = importer.report {
                    if importer.isRunning {
                        Section {
                            VStack(alignment: .leading, spacing: 10) {
                                ProgressView(value: Double(r.done), total: Double(max(r.total, 1)))
                                Text(r.current.isEmpty ? "Looking for music…" : r.current).lineLimit(1)
                                if r.total > 0 { Text("\(r.done) of \(r.total)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                            }
                            .padding(.vertical, 6)
                        }
                    }
                    if !importer.isRunning, r.total == 0, r.failures.isEmpty {
                        ContentUnavailableView("No music found there", systemImage: "folder.badge.questionmark", description: Text("Open the folder that holds your music, then tap Open."))
                            .listRowBackground(Color.clear)
                    } else {
                        Section {
                            LabeledContent("Added", value: r.added, format: .number)
                            if r.duplicates > 0 { LabeledContent("Already in your library", value: r.duplicates, format: .number) }
                            ForEach(r.playlists, id: \.self) { Label($0, systemImage: "music.note.list") }
                        }
                    }
                    if !r.failures.isEmpty {
                        Section("Not imported") { ForEach(r.failures) { f in VStack(alignment: .leading) { Text(f.name).lineLimit(1); Text(f.reason).font(.caption).foregroundStyle(.secondary) } } }
                    }
                }
            }
            .navigationTitle(importer.isRunning ? "Importing" : "Import finished").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if importer.isRunning { ToolbarItem(placement: .cancellationAction) { Button("Stop", role: .cancel) { importer.cancel() } } } else {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { importer.dismiss() } }
                }
            }
        }
        .presentationDetents([.medium, .large]).interactiveDismissDisabled(importer.isRunning)
        .sensoryFeedback(.success, trigger: importer.isRunning) { was, now in was && !now }
    }
}

struct EditTrackSheet: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State var track: Track
    @State private var year = ""
    @State private var number = ""
    @State private var disc = ""
    @State private var photo: PhotosPickerItem?
    @State private var image: Data?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 16) {
                        if let image, let ui = UIImage(data: image) { Image(uiImage: ui).resizable().scaledToFill().frame(width: 88, height: 88).clipShape(.rect(cornerRadius: 12)) } else { Cover(track, size: 88, corner: 12) }
                        PhotosPicker("Choose Artwork", selection: $photo, matching: .images)
                    }
                } footer: { if !track.album.isEmpty { Text("New artwork applies to the whole album.") } }
                Section {
                    field("Title", $track.title)
                    field("Artist", $track.artist)
                    field("Album", $track.album)
                    field("Album artist", $track.albumArtist)
                    field("Genre", $track.genre)
                }
                Section {
                    field("Year", $year).keyboardType(.numberPad)
                    field("Track number", $number).keyboardType(.numberPad)
                    field("Disc number", $disc).keyboardType(.numberPad)
                }
                Section { LabeledContent("File", value: track.qualityLabel); LabeledContent("Length", value: track.duration.clock) }
            }
            .navigationTitle("Edit info").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(track.title.trimmingCharacters(in: .whitespaces).isEmpty) }
            }
            .onAppear { (year, number, disc) = (track.year.map(String.init) ?? "", track.trackNo.map(String.init) ?? "", track.discNo.map(String.init) ?? "") }
            .task(id: photo) {
                guard let data = try? await photo?.loadTransferable(type: Data.self), let ui = UIImage(data: data) else { return }
                image = ui.jpeg(side: 1200) // Photos can be huge; covers needn't be.
            }
        }
    }

    private func field(_ label: String, _ text: Binding<String>) -> some View {
        LabeledContent(label) { TextField(label, text: text, prompt: Text("—")).multilineTextAlignment(.trailing).accessibilityLabel(label) }
    }
    private func save() {
        let edit = MetadataEdit(title: track.title, artist: track.artist, album: track.album, albumArtist: track.albumArtist, genre: track.genre, year: UInt32(year), trackNo: UInt32(number), discNo: UInt32(disc))
        guard library.edit({ core -> Void in
            _ = try core.updateMetadata(trackId: track.id, edit: edit)
            if let image { _ = try core.setArtwork(trackId: track.id, image: image) }
        }) != nil else { return }
        player.refreshQueue()
        library.say("Saved")
        dismiss()
    }
}
