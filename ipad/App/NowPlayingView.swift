// SPDX-License-Identifier: GPL-3.0-or-later
import AVKit
import SwiftUI

private enum Panel { case lyrics, queue }

struct NowPlayingView: View {
    var navigator: Navigator
    var artwork: Namespace.ID
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette
    @Environment(\.calm) private var calm
    @State private var panel: Panel?

    var body: some View {
        GeometryReader { space in
            // Landscape and wide windows show the song and its words side by side.
            let columns = space.size.width >= 760 && space.size.width > space.size.height * 0.9
            VStack(spacing: 0) {
                HStack {
                    IconButton(symbol: "chevron.down", label: "Close the player") {
                        navigator.showsNowPlaying = false
                    }
                    .keyboardShortcut(.escape, modifiers: [])
                    Spacer()
                    RoutePicker().frame(width: 44, height: 44).accessibilityLabel(Text("Choose audio output"))
                }
                .padding(.horizontal, 12)
                if let track = model.player.current {
                    if columns {
                        HStack(spacing: 32) {
                            player(track, compact: false).frame(width: min(460, space.size.width * 0.42))
                            VStack {
                                Picker("Panel", selection: Binding(get: { panel ?? .lyrics }, set: { panel = $0 })) {
                                    Text("Lyrics").tag(Panel.lyrics)
                                    Text("Queue").tag(Panel.queue)
                                }
                                .pickerStyle(.segmented)
                                if panel == .queue { QueuePanel() } else { LyricsPanel() }
                            }
                        }
                        .padding(.horizontal, 24)
                    } else {
                        if let panel {
                            Group {
                                if panel == .queue { QueuePanel() } else { LyricsPanel() }
                            }
                            .padding(.horizontal, 20)
                        }
                        player(track, compact: panel != nil || space.size.height < 640)
                            .frame(maxWidth: 560)
                            .padding(.horizontal, 24)
                        HStack(spacing: 24) {
                            IconButton(symbol: "quote.bubble", label: "Lyrics", selected: panel == .lyrics) {
                                panel = panel == .lyrics ? nil : .lyrics
                            }
                            IconButton(symbol: "list.bullet", label: "Queue", selected: panel == .queue) {
                                panel = panel == .queue ? nil : .queue
                            }
                        }
                    }
                } else {
                    Notice(symbol: "music.note", title: "Nothing is playing")
                }
                Spacer(minLength: 0)
            }
            .animation(Motion.defaultSpatial.animation(calm), value: panel)
        }
        .background {
            LinearGradient(colors: [Color(palette.primaryContainer), Color(palette.surface)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
        .gesture(DragGesture(minimumDistance: 40).onEnded { drag in
            if drag.translation.height > 120 && abs(drag.translation.width) < 80 {
                navigator.showsNowPlaying = false
            }
        })
        .accessibilityAction(.escape) { navigator.showsNowPlaying = false }
    }

    private func player(_ track: Track, compact: Bool) -> some View {
        let player = model.player
        return VStack(spacing: compact ? 8 : 16) {
            if !compact {
                Artwork(seed: track.artworkSeed, picture: model.picture(of: track), corner: 32)
                    .matchedGeometryEffect(id: "artwork", in: artwork)
                    .frame(maxWidth: 440, maxHeight: 440)
                    .scaleEffect(player.isPlaying || calm ? 1 : 0.9)
                    .animation(Motion.slowSpatial.animation(calm), value: player.isPlaying)
                    .layoutPriority(-1)
            }
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: track.title).font(.title2.bold()).lineLimit(1)
                    Button {
                        if !track.artistID.isEmpty { navigator.open(.catalog(.artist(track.artistID))) }
                    } label: {
                        Text(verbatim: track.artist).lineLimit(1)
                            .foregroundStyle(Color(palette.onSurfaceVariant))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                IconButton(symbol: model.library.isLiked(track.id) ? "heart.fill" : "heart", label: "Like",
                           selected: model.library.isLiked(track.id)) { Task { await model.toggleLike(track) } }
                Menu {
                    TrackMenu(track: track)
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Song options"))
            }
            if player.state == .failed {
                VStack(spacing: 8) {
                    Text(explanation(player.problem)).foregroundStyle(Color(palette.error))
                        .multilineTextAlignment(.center)
                    HStack {
                        Chip(title: "Try again", symbol: "arrow.clockwise") { player.retry() }
                        if player.problem == .signInRequired {
                            Chip(title: "Sign in", symbol: "person.badge.key") { navigator.showsSignIn = true }
                        }
                    }
                }
            } else if player.state == .loading {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Loading…").font(.footnote)
                }
            }
            SeekBar(player: player)
            HStack(spacing: compact ? 12 : 20) {
                IconButton(symbol: "shuffle", label: "Shuffle", selected: player.queue.shuffled) {
                    player.setShuffle(!player.queue.shuffled)
                }
                IconButton(symbol: "backward.fill", label: "Previous") { player.previous() }
                    .keyboardShortcut(.leftArrow, modifiers: .command)
                PlayButton(playing: player.isPlaying, size: compact ? 64 : 80) { player.toggle() }
                IconButton(symbol: "forward.fill", label: "Next") { player.next() }
                    .keyboardShortcut(.rightArrow, modifiers: .command)
                IconButton(symbol: player.queue.repeatMode == .one ? "repeat.1" : "repeat", label: "Repeat",
                           selected: player.queue.repeatMode != .off) { player.cycleRepeat() }
            }
        }
    }
}

/// By itself, so that only this follows the position.
private struct SeekBar: View {
    let player: PlayerModel
    @Environment(\.palette) private var palette
    @State private var dragged: Double?
    @State private var scrubbing = false

    var body: some View {
        let duration = Double(max(1, player.durationMs))
        let shown = dragged ?? Double(player.positionMs)
        VStack(spacing: 2) {
            // A drag seeks when it ends; a step from VoiceOver or a
            // keyboard, which has no end, seeks at once.
            Slider(value: Binding(get: { min(shown, duration) },
                                  set: { if scrubbing { dragged = $0 } else { player.seek(ms: Int($0)) } }),
                   in: 0 ... duration) {
                Text("Position")
            } onEditingChanged: { editing in
                scrubbing = editing
                if !editing, let target = dragged {
                    player.seek(ms: Int(target))
                    dragged = nil
                }
            }
            .onChange(of: player.current?.id) { dragged = nil }
            HStack {
                Text(verbatim: timeString(ms: Int(shown)))
                Spacer()
                Text(verbatim: timeString(ms: player.durationMs))
            }
            .accessibilityElement(children: .combine)
            .font(.caption.monospacedDigit())
            .foregroundStyle(Color(palette.onSurfaceVariant))
        }
    }
}

private func explanation(_ problem: PlaybackProblem?) -> LocalizedStringKey {
    switch problem {
    case .unavailable: return "This song is not available."
    case .refused: return "YouTube Music refused to play this song."
    case .signInRequired: return "Sign in to YouTube Music to play the whole song."
    case .offline: return "No connection. Check the network."
    default: return "This song could not be played."
    }
}

private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        return picker
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

struct QueuePanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette

    var body: some View {
        @Bindable var model = model
        let queue = model.player.queue
        List {
            Toggle("Keep playing similar songs", isOn: $model.settings.autoplay)
                .listRowBackground(Color.clear)
            if !queue.manual.isEmpty {
                Section {
                    ForEach(queue.manual) { row($0) }
                        .onMove { model.player.moveManual(from: $0, to: $1) }
                        .onDelete { offsets in
                            for id in offsets.map({ queue.manual[$0].id }) { model.player.remove(id) }
                        }
                } header: {
                    HStack {
                        Text("Next in queue")
                        Spacer()
                        Button("Clear") { model.player.clearManual() }
                    }
                }
            }
            Section {
                if queue.upcoming.isEmpty && queue.manual.isEmpty {
                    Text("Nothing up next").foregroundStyle(Color(palette.onSurfaceVariant))
                        .listRowBackground(Color.clear)
                }
                ForEach(queue.upcoming) { row($0) }
                    .onMove { model.player.moveUpcoming(from: $0, to: $1) }
                    .onDelete { offsets in
                        for id in offsets.map({ queue.upcoming[$0].id }) { model.player.remove(id) }
                    }
            } header: {
                Text("Coming up")
            }
        }
        .listStyle(.plain)
        // No edit mode: rows stay tappable, and holding one drags it.
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder private func row(_ item: QueueItem) -> some View {
        if let track = model.track(item.trackID) {
            Button { model.player.jump(to: item.id) } label: {
                HStack {
                    Artwork(seed: track.artworkSeed, picture: model.picture(of: track), corner: 6, small: true)
                        .frame(width: 40, height: 40)
                    VStack(alignment: .leading) {
                        Text(verbatim: track.title).lineLimit(1)
                        Text(verbatim: track.artist).font(.caption).lineLimit(1)
                            .foregroundStyle(Color(palette.onSurfaceVariant))
                    }
                    Spacer()
                    if item.origin == .autoplay {
                        Image(systemName: "infinity").accessibilityLabel(Text("Added automatically"))
                            .foregroundStyle(Color(palette.outline))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(Color.clear)
            .contextMenu {
                Button(role: .destructive) { model.player.remove(item.id) } label: {
                    Label("Remove from queue", systemImage: "minus.circle")
                }
            }
        }
    }
}
