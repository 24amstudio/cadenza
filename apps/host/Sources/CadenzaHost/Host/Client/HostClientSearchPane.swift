import AppKit
import SwiftUI

struct HostClientSearchPane: View {
    @Bindable var model: HostModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Search in", selection: $model.clientScope) {
                ForEach(HostClientSearchScope.allCases) { scope in
                    Text(scope.title).tag(scope)
                }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 8) {
                TextField("Songs, artists, albums", text: $model.clientQuery)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(model.searchClient)
                    .accessibilityLabel("Search Apple Music")
                Button(action: model.searchClient) {
                    Label("Search", systemImage: "magnifyingglass")
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.clientSearching || model.service == nil)
            }

            if model.clientSearching {
                ProgressView("Searching…")
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if model.clientResults.isEmpty {
                ContentUnavailableView(
                    model.clientSearchMessage ?? "Search for a song",
                    systemImage: model.clientSearchMessage == nil ? "music.note.list" : "magnifyingglass",
                    description: Text(emptyDescription)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.clientResults, id: \.identity) { song in
                    HostClientSongRow(model: model, song: song)
                }
                .listStyle(.inset)
            }
        }
        .padding(.trailing, 8)
    }

    private var emptyDescription: String {
        if model.clientSearching { return "Apple Music results will appear here." }
        if model.clientQuery.isEmpty { return "Search Apple Music or your Music library." }
        return "Try another title, artist, or album."
    }
}

struct HostClientSongRow: View {
    @Bindable var model: HostModel
    let song: Song

    var body: some View {
        HStack(spacing: 12) {
            HostClientArtwork(model: model, song: song, side: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(song.title)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(song.artist)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if !song.album.isEmpty {
                    Text(song.album)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            Button {
                model.playClientSong(song)
            } label: {
                Image(systemName: "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .help("Play \(song.title) now")
            .accessibilityLabel("Play \(song.title) now")
            .disabled(model.controlling || model.service?.queue.busy != false)
            Menu {
                Button("Play Now") { model.playClientSong(song) }
                Button("Play Next") { model.playClientSongNext(song) }
                Button("Add to Queue") { model.enqueueClientSong(song) }
                if song.source == "library" {
                    Divider()
                    Button("Add to Favorites") { model.favoriteClientSong(song) }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton)
            .help("More actions for \(song.title)")
            .disabled(model.controlling || model.service?.queue.busy != false)
        }
        .padding(.vertical, 5)
    }
}

struct HostClientArtwork: View {
    @Bindable var model: HostModel
    let song: Song
    let side: CGFloat
    @State private var imageData: Data?

    var body: some View {
        Group {
            if let imageData, let image = NSImage(data: imageData) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: side * 0.34, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: side, height: side)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityHidden(true)
        .task(id: song.artworkUrl) {
            imageData = nil
            guard let url = song.artworkUrl, let artwork = model.service?.artwork else { return }
            imageData = try? await artwork.data(for: url)
        }
    }
}
