import SwiftUI

struct HostClientPlaybackPane: View {
    @Bindable var model: HostModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let current = model.snapshot?.current {
                    HostClientNowPlaying(model: model, current: current)
                    Divider()
                }
                HostClientQueue(model: model)
            }
            .padding(.leading, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct HostClientNowPlaying: View {
    @Bindable var model: HostModel
    let current: CurrentPlayback
    @State private var seeking = false
    @State private var seekPosition = 0.0
    @State private var adjustingVolume = false
    @State private var volumePosition = 0.0

    private var duration: Double { Double(max(current.song.durationMs ?? 0, 1)) }
    private var position: Double { Double(current.positionMs).clamped(to: 0...duration) }
    private var volume: Double { Double(model.snapshot?.volume ?? 0).clamped(to: 0...100) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 16) {
                HostClientArtwork(model: model, song: current.song, side: 136)
                VStack(alignment: .leading, spacing: 7) {
                    Text(current.song.title)
                        .font(.title2.weight(.semibold))
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(current.song.artist)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if current.isLiveRadio {
                        Label("Live", systemImage: "dot.radiowaves.left.and.right")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.secondary)
                    } else if current.requesterName != "Cadenza Host" {
                        Text("Requested by \(current.requesterName)")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)

            if !current.isLiveRadio, let durationMs = current.song.durationMs, durationMs > 0 {
                Slider(
                    value: Binding(
                        get: { seeking ? seekPosition : position },
                        set: { seekPosition = $0 }),
                    in: 0...Double(durationMs),
                    onEditingChanged: { editing in
                        if editing {
                            seekPosition = position
                            seeking = true
                        } else {
                            seeking = false
                            model.controlClient(
                                CommandAction(kind: "playback.seek", positionMs: Int64(seekPosition)))
                        }
                    }
                )
                .disabled(model.controlling)
                .accessibilityLabel("Playback position")
                HStack {
                    Text(HostClientTime.string(Int64(seeking ? seekPosition : position)))
                    Spacer()
                    Text(HostClientTime.string(durationMs))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 22) {
                Button {
                    model.controlClient(CommandAction(kind: "playback.previous"))
                } label: {
                    Label("Previous", systemImage: "backward.end.fill")
                }
                .help("Previous song")
                Button {
                    model.controlClient(
                        CommandAction(kind: model.snapshot?.playing == true ? "playback.pause" : "playback.resume"))
                } label: {
                    Label(
                        model.snapshot?.playing == true ? "Pause" : "Play",
                        systemImage: model.snapshot?.playing == true ? "pause.fill" : "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .help(model.snapshot?.playing == true ? "Pause" : "Play")
                Button {
                    model.controlClient(CommandAction(kind: "playback.skip"))
                } label: {
                    Label("Next", systemImage: "forward.end.fill")
                }
                .help("Next song")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(model.controlling)
            .frame(maxWidth: .infinity)

            if let snapshot = model.snapshot {
                HStack(spacing: 10) {
                    Image(systemName: "speaker.fill")
                        .foregroundStyle(.secondary)
                    Slider(
                        value: Binding(
                            get: { adjustingVolume ? volumePosition : volume },
                            set: { volumePosition = $0 }),
                        in: 0...100,
                        onEditingChanged: { editing in
                            if editing {
                                volumePosition = volume
                                adjustingVolume = true
                            } else {
                                adjustingVolume = false
                                model.controlClient(
                                    CommandAction(kind: "playback.volume", percent: Int(volumePosition.rounded())))
                            }
                        }
                    )
                    .disabled(model.controlling)
                    .accessibilityLabel("Music volume")
                    Text("\(Int(adjustingVolume ? volumePosition.rounded() : Double(snapshot.volume)))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)
                }
            }
        }
        .onChange(of: current.occurrenceId) { _, _ in
            seeking = false
            adjustingVolume = false
        }
    }
}

struct HostClientQueue: View {
    @Bindable var model: HostModel

    var body: some View {
        let items = model.clientQueue
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Playing Next")
                    .font(.headline)
                Spacer()
                Text("\(items.count)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let issue = model.snapshot?.issue {
                Label(issue, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Rebuild Queue From Music") { model.selectedSection = .music }
                    .buttonStyle(.link)
            }

            if items.isEmpty {
                Text("No songs are waiting in Music.")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ForEach(items.indices, id: \.self) { index in
                    let item = items[index]
                    HostClientQueueRow(model: model, item: item, index: index, count: items.count)
                    if index < items.count - 1 { Divider().padding(.leading, 50) }
                }
            }

            if let autoPlay = model.snapshot?.autoPlay, !autoPlay.isEmpty {
                Divider().padding(.top, 5)
                Text("AutoPlay")
                    .font(.headline)
                ForEach(Array(autoPlay.enumerated()), id: \.offset) { _, item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).lineLimit(1)
                        Text(item.artist).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .padding(.vertical, 3)
                }
            }
        }
    }
}

struct HostClientQueueRow: View {
    @Bindable var model: HostModel
    let item: HostClientQueueItem
    let index: Int
    let count: Int

    var body: some View {
        HStack(spacing: 10) {
            HostClientArtwork(model: model, song: item.song, side: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.song.title)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(item.song.artist + " · " + item.requesterName)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Menu {
                if index > 0 {
                    Button("Move Earlier") { model.moveClientQueueItem(item.token, to: index - 1) }
                }
                if index < count - 1 {
                    Button("Move Later") { model.moveClientQueueItem(item.token, to: index + 1) }
                }
                Divider()
                Button("Remove from Queue", role: .destructive) {
                    model.removeClientQueueItem(item.token)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton)
            .help("Queue actions for \(item.song.title)")
            .disabled(
                model.controlling || model.service?.queue.busy != false
                    || model.snapshot?.synchronized != true)
        }
        .padding(.vertical, 3)
    }
}

enum HostClientTime {
    static func string(_ milliseconds: Int64) -> String {
        let seconds = max(0, milliseconds / 1_000)
        return "\(seconds / 60):" + String(format: "%02lld", seconds % 60)
    }
}
