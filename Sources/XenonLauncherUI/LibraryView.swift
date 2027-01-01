import SwiftUI
import UniformTypeIdentifiers
import XenonIOS

struct LibraryView: View {
    var library: GameLibrary
    var live: LiveModel
    var store: SettingsStore
    var play: (Game, LiveLobby?) -> Void

    private enum Sheet: Identifiable {
        case settings, live
        var id: Self { self }
    }

    @State private var sheet: Sheet?
    @State private var isImporting = false
    @State private var importsFolder = true
    @State private var problem: String?
    @State private var unpacking: Set<Game.ID> = []

    var body: some View {
        NavigationStack {
            ScrollView {
                if library.games.isEmpty {
                    welcome
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 14)], spacing: 14) {
                        ForEach(shown) { game in
                            GameCard(game: game, isUnpacking: unpacking.contains(game.id), play: { play(game, nil) },
                                     unpack: { unpack(game) })
                                .contextMenu {
                                    if game.unpackedPath != nil {
                                        Button("Delete unpacked files", systemImage: "xmark.bin", role: .destructive) {
                                            attempt { try library.deleteUnpacked(game.id) }
                                        }
                                    }
                                    Button("Remove from library", systemImage: "trash", role: .destructive) {
                                        attempt { try library.remove(game.id) }
                                    }
                                }
                        }
                    }
                    .padding()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.backdrop.ignoresSafeArea())
            .navigationTitle("Library")
            .toolbar { toolbar }
        }
        .preferredColorScheme(.dark)
        .tint(Theme.emerald)
        // The Files picker on iOS, an open panel on a Mac.
        .fileImporter(isPresented: $isImporting, allowedContentTypes: importsFolder ? [.folder] : [.item]) { result in
            do {
                try library.add(result.get())
            } catch let error as CocoaError where error.code == .userCancelled {
                // nothing chosen
            } catch {
                problem = error.localizedDescription
            }
        }
        .alert("This cannot be done", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
            Button("OK") {}
        } message: {
            Text(problem ?? "")
        }
        .sheet(item: $sheet) { which in
            switch which {
            case .settings: SettingsView(store: store).sheetStyle("Settings") { sheet = nil }
            case .live:
                LiveView(live: live, library: library) { game, lobby in
                    sheet = nil
                    play(game, lobby)
                }
                .sheetStyle("XenonLive") { sheet = nil }
            }
        }
    }

    private var shown: [Game] {
        library.games.sorted { ($0.lastPlayedAt ?? $0.addedAt) > ($1.lastPlayedAt ?? $1.addedAt) }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { sheet = .live } label: {
                if let card = live.card {
                    GamerscoreLabel(score: card.gamerscore)
                } else {
                    Image(systemName: "person.crop.circle")
                }
            }
            .accessibilityLabel("XenonLive")
            Button("Settings", systemImage: "gearshape") { sheet = .settings }
            Menu("Add", systemImage: "plus") {
                Button("Extracted disc folder", systemImage: "folder") { choose(folder: true) }
                Button("Content package", systemImage: "shippingbox") { choose(folder: false) }
            }
        }
    }

    private var welcome: some View {
        VStack(spacing: 18) {
            Image(systemName: "gamecontroller.fill").font(.system(size: 52)).foregroundStyle(Theme.emerald)
            Text("Add your first game").font(.title2.bold())
            Text("Choose the folder of a disc you own and extracted, or a content package. The files stay where they are. A package can be unpacked for its title.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack {
                Button("Choose folder", systemImage: "folder") { choose(folder: true) }.buttonStyle(.borderedProminent)
                Button("Choose package", systemImage: "shippingbox") { choose(folder: false) }.buttonStyle(.bordered)
            }
            Text("\(xenon_port_count()) titles can run in this build").font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: 420)
        .padding(.horizontal)
        .padding(.top, 48)
        .frame(maxWidth: .infinity)
    }

    private func choose(folder: Bool) {
        importsFolder = folder
        isImporting = true
    }

    private func attempt(_ action: () throws -> Void) {
        do {
            try action()
        } catch {
            problem = error.localizedDescription
        }
    }

    private func unpack(_ game: Game) {
        unpacking.insert(game.id)
        Task {
            do {
                try await library.unpack(game.id)
            } catch {
                problem = error.localizedDescription
            }
            unpacking.remove(game.id)
        }
    }
}

struct GameCard: View {
    var game: Game
    var isUnpacking = false
    var play: () -> Void
    var unpack: () -> Void = {}

    var body: some View {
        HStack(spacing: 14) {
            cover
            VStack(alignment: .leading, spacing: 5) {
                Text(game.name).font(.headline).lineLimit(2)
                Text("\(game.kind) · \(game.titleIDText)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                HStack {
                    if game.gamerscore > 0 {
                        GamerscoreLabel(score: game.gamerscore).font(.caption).foregroundStyle(Theme.emerald)
                    }
                    Spacer()
                    if isUnpacking {
                        ProgressView().controlSize(.small)
                    } else if game.unpackedPath != nil {
                        Label("Unpacked", systemImage: "checkmark").font(.caption).foregroundStyle(Theme.emerald)
                    } else if game.isPackage {
                        Button("Unpack", systemImage: "shippingbox.and.arrow.backward", action: unpack)
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                    if game.port != nil {
                        Button("Play", systemImage: "play.fill", action: play)
                            .buttonStyle(.borderedProminent).controlSize(.small)
                    } else {
                        Text("No port in this build").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(12)
        .card()
    }

    @ViewBuilder
    private var cover: some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        if let data = game.thumbnail, let image = Image(data: data) {
            image.resizable().scaledToFill().frame(width: 72, height: 72).clipShape(shape)
        } else {
            Image(systemName: "opticaldisc").font(.system(size: 30)).foregroundStyle(Theme.emerald)
                .frame(width: 72, height: 72)
                .background(Theme.emerald.opacity(0.14), in: shape)
        }
    }
}

private extension Image {
    init?(data: Data) {
        #if os(iOS)
        guard let image = UIImage(data: data) else { return nil }
        self.init(uiImage: image)
        #else
        guard let image = NSImage(data: data) else { return nil }
        self.init(nsImage: image)
        #endif
    }
}
