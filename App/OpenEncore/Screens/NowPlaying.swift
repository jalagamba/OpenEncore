import AVKit
import SwiftUI
import OpenEncoreCore

struct MiniPlayer: View {
    @Environment(Player.self) private var player
    @Environment(Settings.self) private var settings
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.dynamicTypeSize) private var typeSize
    let open: () -> Void

    private var fraction: Double { player.duration > 0 ? min(player.elapsed / player.duration, 1) : 0 }

    var body: some View {
        if let track = player.current {
            let progress = settings.look.miniProgress
            HStack(spacing: 6) {
                Button(action: open) {
                    HStack(spacing: 10) {
                        Cover(track, size: 34, corner: 8)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(track.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            if placement != .inline, !typeSize.isAccessibilitySize { Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                            if progress == .line, placement != .inline {
                                Capsule().fill(.primary.opacity(0.18)).frame(height: 2.5)
                                    .overlay(alignment: .leading) { GeometryReader { g in Capsule().fill(.tint).frame(width: g.size.width * fraction) } }
                                    .padding(.top, 2).accessibilityHidden(true)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Now playing: \(track.title) by \(track.artist)")
                .accessibilityHint("Opens the player")
                PlayButton(size: progress == .ring ? 14 : 20).frame(width: 40, height: 40)
                    .background {
                        if progress == .ring {
                            ZStack {
                                Circle().stroke(.primary.opacity(0.16), lineWidth: 2.5)
                                Circle().trim(from: 0, to: fraction).stroke(.tint, style: .init(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
                            }
                            .frame(width: 32, height: 32).accessibilityHidden(true)
                        }
                    }
                if placement != .inline {
                    IconButton("Next", "forward.fill", width: 40) { player.next() }.font(.callout)
                }
            }
            .buttonStyle(.plain)
            .padding(.leading, 8).padding(.trailing, 6)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
    }
}

/// A symbol whose whole frame takes the tap, not just the glyph.
struct IconButton: View {
    let label: String, symbol: String
    var width: CGFloat, height: CGFloat
    let action: () -> Void
    init(_ label: String, _ symbol: String, width: CGFloat = 44, height: CGFloat = 44, action: @escaping () -> Void) {
        (self.label, self.symbol, self.width, self.height, self.action) = (label, symbol, width, height, action)
    }
    var body: some View {
        Button(action: action) { Image(systemName: symbol).frame(width: width, height: height).contentShape(.rect) }.accessibilityLabel(label)
    }
}

struct PlayButton: View {
    @Environment(Player.self) private var player
    let size: CGFloat
    var body: some View {
        Button { player.togglePlay() } label: {
            ZStack {
                if player.isBuffering && player.isPlaying { ProgressView().controlSize(size > 30 ? .large : .regular) } else {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: size)).contentTransition(.symbolEffect(.replace.downUp))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(.rect)
        }
        .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
        .sensoryFeedback(.impact(weight: .medium), trigger: player.isPlaying)
    }
}

struct NowPlayingScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    let go: (Route) -> Void
    @State private var panel: Panel?
    enum Panel: String, Identifiable { case queue, sound; var id: String { rawValue } }

    var body: some View {
        let look = app.settings.look
        PlayerContent(go: go, panel: $panel)
            .environment(\.openRoute, go)
            // Only the app's own backdrop can be light; the others are always dark.
            .preferredColorScheme(look.playerBackground == .theme ? look.mode.scheme : .dark)
            .sheet(item: $panel) { panel in
                switch panel {
                case .queue: QueueSheet()
                case .sound: NavigationStack { PlaybackScreen().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { self.panel = nil } } } }
                }
            }
    }
}

private struct PlayerContent: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let go: (Route) -> Void
    @Binding var panel: NowPlayingScreen.Panel?
    /// How far the artwork has been dragged sideways.
    @State private var pull: CGFloat = 0

    var body: some View {
        let look = app.settings.look, shades = shades
        GeometryReader { screen in
            let compact = screen.size.height < 700
            if let track = player.current {
                VStack(spacing: 0) {
                    top(track)
                    Spacer(minLength: 8)
                    art(track, side: min(screen.size.width - 56, screen.size.height * (compact ? 0.38 : 0.45)))
                        .offset(x: pull * 0.6).opacity(1 - min(abs(pull) / 500, 0.5))
                        .contentShape(.rect)
                        .gesture(swipe)
                        .onTapGesture(count: 2) { like(track) }
                    Spacer(minLength: compact ? 10 : 22)
                    titles(track)
                    Scrubber(style: look.progress).padding(.top, compact ? 8 : 18)
                    transport.padding(.top, compact ? 4 : 12)
                    Spacer(minLength: 8)
                    bottom(track)
                }
                .padding(.horizontal, 28).padding(.bottom, 10)
                .frame(width: screen.size.width, height: screen.size.height)
                .background(alignment: .top) {
                    if look.playerArt == .full {
                        Cover(track, size: screen.size.width, corner: 0)
                            .mask(LinearGradient(stops: [.init(color: .black, location: 0.6), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                            // Darkened behind the buttons, so they show on any cover.
                            .overlay(alignment: .top) { LinearGradient(colors: [(scheme == .dark ? Color.black : .white).opacity(0.5), .clear], startPoint: .top, endPoint: .bottom).frame(height: 150) }
                            .ignoresSafeArea(edges: .top)
                            .id(track.id).transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.35), value: track.id)
            } else {
                ContentUnavailableView("Nothing playing", systemImage: "music.note").onAppear { dismiss() }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .background { backdrop.ignoresSafeArea() }
        .tint(shades.accent.color).environment(\.onAccent, shades.onAccent.color)
    }

    private var shades: Shades { app.shades(scheme) }

    /// Swiping the artwork sideways changes songs.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 20)
            .onChanged { if abs($0.translation.width) > abs($0.translation.height) || pull != 0 { pull = $0.translation.width } }
            .onEnded { drag in
                let far = pull + (drag.predictedEndTranslation.width - drag.translation.width) * 0.3
                withAnimation(reduceMotion ? nil : .spring(duration: 0.4)) { pull = 0 }
                if far < -90 { player.next() } else if far > 90 { player.previous() }
            }
    }

    private func like(_ track: Track) {
        library.toggleLike(track)
        player.refreshQueue()
    }

    @ViewBuilder private var backdrop: some View {
        let playing = player.isPlaying && !reduceMotion
        switch app.settings.look.playerBackground {
        case .colors: Afterglow(palette: app.palette, moving: playing)
        case .theme: Backdrop()
        case .black: Color.black
        case .blur:
            ZStack {
                Color.black
                if let track = player.current {
                    Color.clear.overlay { Cover(track, size: 900, corner: 0).blur(radius: 60, opaque: true) }.clipped().opacity(0.6)
                }
            }
        }
    }

    @ViewBuilder private func art(_ track: Track, side: CGFloat) -> some View {
        let resting: CGFloat = player.isPlaying || reduceMotion ? 1 : 0.88
        switch app.settings.look.playerArt {
        case .cover:
            Cover(track, size: side, corner: 22)
                .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.25), radius: 30, y: 18)
                .scaleEffect(resting).animation(.spring(duration: 0.5, bounce: 0.25), value: player.isPlaying)
                .id(track.id).transition(.opacity)
        case .circle:
            ZStack {
                Circle().stroke(.primary.opacity(0.15), lineWidth: 5)
                Circle().trim(from: 0, to: player.duration > 0 ? min(player.elapsed / player.duration, 1) : 0)
                    .stroke(.tint, style: .init(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(-90)).animation(.linear(duration: 0.25), value: player.elapsed)
                Cover(track, corner: 0).clipShape(.circle).padding(16)
                    .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.25), radius: 24, y: 12)
                    .scaleEffect(resting).animation(.spring(duration: 0.5, bounce: 0.25), value: player.isPlaying)
            }
            .frame(width: side, height: side).accessibilityHidden(true)
            .id(track.id).transition(.opacity)
        case .cassette:
            Cassette(track: track, width: side, turning: player.isPlaying && !reduceMotion)
                .shadow(color: .black.opacity(scheme == .dark ? 0.5 : 0.3), radius: 24, y: 14)
                .frame(height: side)
                .id(track.id).transition(.opacity)
        case .record:
            Record(track: track, side: side, spinning: player.isPlaying && !reduceMotion)
                .shadow(color: .black.opacity(scheme == .dark ? 0.5 : 0.3), radius: 26, y: 16)
                .id(track.id).transition(.opacity)
        case .full: Color.clear.frame(height: side)
        }
    }

    private func top(_ track: Track) -> some View {
        HStack {
            IconButton("Close", "chevron.down") { dismiss() }.font(.headline).glassEffect(.regular.interactive(), in: .circle)
            Spacer()
            Text(track.album.isEmpty ? "Single" : track.album).font(.footnote.weight(.medium)).lineLimit(1)
            Spacer()
            Menu { TrackMenu(track: track) } label: { Image(systemName: "ellipsis").font(.headline).frame(width: 44, height: 44).contentShape(.rect).glassEffect(.regular.interactive(), in: .circle) }
                .accessibilityLabel("More")
        }
        .buttonStyle(.plain).padding(.top, 6)
    }

    private func titles(_ track: Track) -> some View {
        let centered = app.settings.look.centeredTitles
        return HStack(alignment: .center, spacing: 14) {
            // Balances the heart, so centered really is the middle.
            if centered { Color.clear.frame(width: 44, height: 1) }
            VStack(alignment: centered ? .center : .leading, spacing: 3) {
                Text(track.title).heading(.title, strong: true).lineLimit(2).minimumScaleFactor(0.75)
                Button { if let a = track.artistStub { go(.artist(a)) } } label: { Text(track.artist).font(.title3).foregroundStyle(.primary.opacity(0.75)).lineLimit(1) }.buttonStyle(.plain)
            }
            .multilineTextAlignment(centered ? .center : .leading)
            .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
            Button { like(track) } label: {
                Image(systemName: track.liked ? "heart.fill" : "heart").font(.title2).foregroundStyle(track.liked ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    .contentTransition(.symbolEffect(.replace)).frame(width: 44, height: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .symbolEffect(.bounce, options: .speed(1.4), value: track.liked)
            .sensoryFeedback(.success, trigger: track.liked) { $1 }
            .accessibilityLabel(track.liked ? "Unlike" : "Like")
        }
    }

    private var transport: some View {
        HStack {
            toggle("Shuffle", "shuffle", on: player.queue.shuffle) { player.toggleShuffle() }
            Spacer()
            IconButton("Previous", "backward.fill", width: 56, height: 56) { player.previous() }.font(.title)
            Spacer()
            playButton
            Spacer()
            IconButton("Next", "forward.fill", width: 56, height: 56) { player.next() }.font(.title)
            Spacer()
            toggle(player.queue.repeat == .one ? "Repeat one" : "Repeat", player.queue.repeat == .one ? "repeat.1" : "repeat", on: player.queue.repeat != .off) { player.cycleRepeat() }
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: player.currentEntryID)
    }

    @ViewBuilder private var playButton: some View {
        let button = PlayButton(size: 32).frame(width: 78, height: 78)
        switch app.settings.look.playButton {
        case .glass: button.glassEffect(.regular.tint(shades.accent.color.opacity(0.35)).interactive(), in: .circle)
        case .filled: button.foregroundStyle(shades.onAccent.color).background(shades.accent.color, in: .circle)
        case .square: button.foregroundStyle(shades.onAccent.color).background(shades.accent.color, in: .rect(cornerRadius: 20 * app.settings.look.corners, style: .continuous))
        case .outline: button.background { Circle().strokeBorder(.tint, lineWidth: 3) }
        case .plain: button.scaleEffect(1.25)
        }
    }

    private func toggle(_ label: String, _ symbol: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.title3.weight(.medium)).foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(0.7)))
                .overlay(alignment: .bottom) { if on { Circle().fill(.tint).frame(width: 4, height: 4).offset(y: 9) } }
                .contentTransition(.symbolEffect(.replace)).frame(width: 44, height: 44).contentShape(.rect)
        }
        .accessibilityLabel(label).accessibilityValue(on ? "On" : "Off").sensoryFeedback(.selection, trigger: on)
    }

    private func bottom(_ track: Track) -> some View {
        HStack(spacing: 0) {
            RoutePicker(tint: UIColor(shades.accent.color)).frame(maxWidth: .infinity).frame(height: 46).accessibilityLabel("AirPlay and output")
            sleepMenu.frame(maxWidth: .infinity)
            soundMenu(track).frame(maxWidth: .infinity)
            Button { panel = .queue } label: { Image(systemName: "list.bullet").frame(maxWidth: .infinity, minHeight: 46).contentShape(.rect) }.accessibilityLabel("Queue")
        }
        .font(.title3).buttonStyle(.plain)
        .glassEffect(.regular, in: .capsule)
    }

    private var sleepMenu: some View {
        Menu {
            if player.sleepTimer != .off { Button("Turn Off Timer", systemImage: "xmark") { player.setSleepTimer(.off) } }
            Button("End of Track", systemImage: player.sleepTimer == .endOfTrack ? "checkmark" : "music.note") { player.setSleepTimer(.endOfTrack) }
            ForEach([5, 15, 30, 45, 60], id: \.self) { m in Button("\(m) Minutes") { player.setSleepTimer(.at(Date().addingTimeInterval(Double(m) * 60))) } }
        } label: {
            Group {
                if case .at(let end) = player.sleepTimer { Text(end, style: .timer).font(.footnote.monospacedDigit().bold()).multilineTextAlignment(.center) } else {
                    Image(systemName: player.sleepTimer == .off ? "moon.zzz" : "moon.zzz.fill")
                }
            }
            .foregroundStyle(player.sleepTimer == .off ? AnyShapeStyle(.primary) : AnyShapeStyle(.tint)).frame(maxWidth: .infinity, minHeight: 46).contentShape(.rect)
        }
        .accessibilityLabel("Sleep timer")
    }

    private func soundMenu(_ track: Track) -> some View {
        Menu {
            Section("Playing \(track.qualityLabel)") {
                Button("Sound and Fades…", systemImage: "slider.vertical.3") { panel = .sound }
            }
            Picker("Speed", systemImage: "gauge.with.needle", selection: Binding(get: { app.settings.playback.speed }, set: { app.settings.playback.speed = $0; player.applySound() })) {
                ForEach(Array(Set([0.75, 0.9, 1, 1.1, 1.25, 1.5, app.settings.playback.speed])).sorted(), id: \.self) { Text($0 == 1 ? "Normal" : "\($0.formatted())×").tag($0) }
            }
            .pickerStyle(.menu)
        } label: {
            Image(systemName: "slider.vertical.3").foregroundStyle(app.settings.equalizerOn || app.settings.playback.colorsSound ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary)).frame(maxWidth: .infinity, minHeight: 46).contentShape(.rect)
        }
        .accessibilityLabel("Sound and quality")
    }
}

/// The cover as the label of a record, turning at 33⅓ from the playback
/// position, so it stops, resumes and jumps with the music.
struct Record: View {
    @Environment(Player.self) private var player
    let track: Track
    let side: CGFloat
    let spinning: Bool

    var body: some View {
        ZStack {
            Canvas { context, size in
                let middle = CGPoint(x: size.width / 2, y: size.height / 2), radius = size.width / 2
                func ring(_ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: middle.x - r, y: middle.y - r, width: r * 2, height: r * 2)) }
                context.fill(ring(radius), with: .color(Color(white: 0.07)))
                for step in stride(from: 0.5, to: 0.97, by: 0.022) { context.stroke(ring(radius * step), with: .color(.white.opacity(0.055)), lineWidth: 1) }
                // Light catching the grooves: it stays put while the record turns.
                let shine = Gradient(stops: [.init(color: .clear, location: 0), .init(color: .white.opacity(0.16), location: 0.1), .init(color: .clear, location: 0.2), .init(color: .clear, location: 0.5),
                                             .init(color: .white.opacity(0.16), location: 0.6), .init(color: .clear, location: 0.7), .init(color: .clear, location: 1)])
                context.fill(ring(radius * 0.98), with: .conicGradient(shine, center: middle, angle: .degrees(-80)))
                context.stroke(ring(radius - 0.5), with: .color(.white.opacity(0.12)), lineWidth: 1)
            }
            TimelineView(.animation(minimumInterval: 1 / 60, paused: !spinning)) { _ in
                Cover(track, size: side * 0.46, corner: 0).clipShape(.circle).rotationEffect(.degrees(player.engine.position * 200))
            }
            Circle().fill(Color(white: 0.07)).frame(width: side * 0.035)
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

/// A tape with the cover on its label. The reels turn with the music, and the
/// tape winds from one to the other as the song goes on.
struct Cassette: View {
    @Environment(Player.self) private var player
    let track: Track
    let width: CGFloat
    let turning: Bool

    var body: some View {
        let height = width * 0.64, window = CGSize(width: width * 0.6, height: height * 0.32)
        ZStack {
            RoundedRectangle(cornerRadius: width * 0.05, style: .continuous).fill(LinearGradient(colors: [Color(white: 0.2), Color(white: 0.1)], startPoint: .top, endPoint: .bottom))
                .overlay { RoundedRectangle(cornerRadius: width * 0.05, style: .continuous).strokeBorder(.white.opacity(0.16), lineWidth: 1) }
            Color.clear.overlay { Cover(track, size: width * 0.88, corner: 0) }
                .frame(width: width * 0.88, height: height * 0.68).clipShape(.rect(cornerRadius: width * 0.03, style: .continuous))
                .offset(y: -height * 0.08)
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !turning)) { _ in
                let position = player.engine.position, done = player.duration > 0 ? min(max(position / player.duration, 0), 1) : 0
                ZStack {
                    Capsule().fill(Color(white: 0.06)).overlay { Capsule().strokeBorder(.white.opacity(0.2), lineWidth: 1) }
                    HStack(spacing: window.width * 0.2) {
                        reel(window.height, wound: 1 - done, angle: position * 90)
                        reel(window.height, wound: done, angle: position * 90)
                    }
                }
                .frame(width: window.width, height: window.height).clipShape(.capsule)
            }
            .offset(y: -height * 0.06)
            HStack(spacing: width * 0.1) { ForEach(0..<4) { _ in Circle().fill(.black.opacity(0.6)).frame(width: width * 0.028) } }.offset(y: height * 0.4)
        }
        .frame(width: width, height: height)
        .accessibilityHidden(true)
    }

    private func reel(_ side: CGFloat, wound: Double, angle: Double) -> some View {
        ZStack {
            Circle().fill(Color(red: 0.28, green: 0.18, blue: 0.13)).frame(width: side * (0.7 + 0.75 * wound))
            Circle().fill(Color(white: 0.92)).frame(width: side * 0.62)
            ForEach(0..<6) { i in Capsule().fill(Color(white: 0.12)).frame(width: side * 0.07, height: side * 0.15).offset(y: -side * 0.2).rotationEffect(.degrees(Double(i) * 60 + angle)) }
        }
        .frame(width: side, height: side)
    }
}

/// A slow drift of the cover's colors.
struct Afterglow: View {
    let palette: Palette
    let moving: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 15, paused: !moving)) { context in
            let t = context.date.timeIntervalSinceReferenceDate / 7
            let x = Float(0.5 + 0.22 * sin(t)), y = Float(0.42 + 0.14 * cos(t * 0.8))
            MeshGradient(width: 3, height: 3, points: [[0, 0], [0.5, 0], [1, 0], [0, 0.45], [x, y], [1, 0.5], [0, 1], [0.5, 1], [1, 1]],
                         colors: [palette.top, palette.top.mix(palette.accent, 0.18), palette.top, palette.top.mix(palette.bottom, 0.35), palette.top.mix(palette.accent, 0.1),
                                  palette.top.mix(palette.bottom, 0.5), palette.bottom, palette.bottom, palette.bottom].map(\.color))
        }
        .accessibilityHidden(true)
    }
}

/// Drag anywhere along it. It thickens while held.
struct Scrubber: View {
    @Environment(Player.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var style = Look.ProgressStyle.bar
    @State private var dragging: Double?
    @GestureState private var held = false

    var body: some View {
        let duration = max(player.duration, 1)
        let shown = dragging ?? min(player.elapsed, duration)
        VStack(spacing: 6) {
            GeometryReader { g in
                ProgressTrack(style: style, fraction: shown / duration, held: held, moving: player.isPlaying && !reduceMotion)
                    .contentShape(.rect)
                    .gesture(DragGesture(minimumDistance: 0)
                        .updating($held) { _, state, _ in state = true }
                        .onChanged { dragging = min(max($0.location.x / g.size.width, 0), 1) * duration }
                        .onEnded { _ in
                            if let dragging { player.seek(to: dragging) }
                            dragging = nil
                        })
            }
            .frame(height: 28)
            .animation(.spring(duration: 0.25), value: held)
            .sensoryFeedback(.selection, trigger: held)
            HStack {
                Text(shown.clock)
                Spacer()
                Text("-" + (duration - shown).clock)
            }
            .font(.caption.monospacedDigit().weight(.medium)).foregroundStyle(.primary.opacity(0.7))
        }
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(shown.clock) of \(duration.clock)")
        .accessibilityAdjustableAction { player.seek(to: player.elapsed + ($0 == .increment ? 15 : -15)) }
    }
}

/// The ways progress can be drawn.
struct ProgressTrack: View {
    let style: Look.ProgressStyle
    let fraction: Double
    var held = false
    var moving = false

    var body: some View {
        GeometryReader { g in
            let x = g.size.width * fraction
            switch style {
            case .bar:
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.22))
                    Rectangle().fill(.primary).frame(width: x)
                }
                .clipShape(.capsule).frame(height: held ? 12 : 6).frame(maxHeight: .infinity)
            case .thick:
                ZStack(alignment: .leading) {
                    Rectangle().fill(.primary.opacity(0.16))
                    Rectangle().fill(.tint).frame(width: x)
                }
                .clipShape(.rect(cornerRadius: 9, style: .continuous)).frame(height: held ? 26 : 18).frame(maxHeight: .infinity)
            case .blocks:
                let count = max(Int(g.size.width / 9), 1)
                HStack(spacing: 3) {
                    ForEach(0..<count, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 2).fill(.tint).opacity(Double(i) + 0.5 < fraction * Double(count) ? 1 : 0.22)
                    }
                }
                .frame(height: held ? 24 : 16).frame(maxHeight: .infinity)
            case .line:
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.25)).frame(height: 2)
                    Capsule().fill(.tint).frame(width: x, height: 2)
                    Circle().fill(.tint).frame(width: held ? 20 : 12).offset(x: x - (held ? 10 : 6))
                }
                .frame(maxHeight: .infinity)
            case .wave:
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !moving)) { context in
                    let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1000) * 4
                    ZStack(alignment: .leading) {
                        Capsule().fill(.primary.opacity(0.25)).frame(width: max(g.size.width - x, 0), height: 4).offset(x: x)
                        Wave(phase: phase, height: held ? 7 : 4).stroke(.tint, style: .init(lineWidth: 4, lineCap: .round, lineJoin: .round)).frame(width: x)
                        Capsule().fill(.tint).frame(width: 5, height: held ? 26 : 18).offset(x: x - 2.5)
                    }
                    .frame(maxHeight: .infinity)
                }
            }
        }
    }

    private struct Wave: Shape {
        let phase: Double, height: Double
        func path(in rect: CGRect) -> Path {
            Path { p in
                for x in stride(from: 0, through: rect.width, by: 2) {
                    let point = CGPoint(x: x, y: rect.midY + sin(x / 7 - phase) * height)
                    x == 0 ? p.move(to: point) : p.addLine(to: point)
                }
            }
        }
    }
}

struct RoutePicker: UIViewRepresentable {
    let tint: UIColor
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = false
        view.tintColor = .label
        return view
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) { view.activeTintColor = tint }
}

struct QueueSheet: View {
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let track = player.current {
                    Section("Now playing") { row(track, current: true) }
                }
                Section {
                    if player.upNext.isEmpty { Text(player.queue.repeat == .off ? "Nothing after this" : "Repeats from here").foregroundStyle(.secondary) }
                    ForEach(player.upNext) { entry in
                        Button { player.jump(to: entry.entryId) } label: { row(entry.track, current: false) }.buttonStyle(.plain)
                    }
                    .onMove(perform: player.moveUpNext)
                    .onDelete { player.removeFromQueue($0.map { player.upNext[$0].entryId }) }
                } header: {
                    HStack {
                        Text("Up next")
                        Spacer()
                        if !player.upNext.isEmpty { Button("Clear") { withAnimation { player.clearUpNext() } }.font(.subheadline) }
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Queue").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Shuffle", systemImage: "shuffle") { withAnimation { player.toggleShuffle() } }.tint(player.queue.shuffle ? nil : .secondary)
                    Button("Repeat", systemImage: player.queue.repeat == .one ? "repeat.1" : "repeat") { player.cycleRepeat() }.tint(player.queue.repeat == .off ? .secondary : nil)
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func row(_ track: Track, current: Bool) -> some View {
        HStack(spacing: 12) {
            Cover(track, size: 42, corner: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(track.title).lineLimit(1).foregroundStyle(current ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if current { PlayingBars(isPlaying: player.isPlaying).foregroundStyle(.tint) }
        }
        .contentShape(.rect)
    }
}
