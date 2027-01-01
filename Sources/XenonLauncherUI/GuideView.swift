import SwiftUI
import XenonIOS

/// Everything about the player's account, in the sheet over the library.
struct LiveView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case account = "Me", leaderboards = "Leaderboards", lobbies = "Lobbies", players = "Recent Players", saves = "Cloud Saves"
        var id: Self { self }

        var icon: String {
            switch self {
            case .account: "person.crop.circle"
            case .leaderboards: "trophy"
            case .lobbies: "dot.radiowaves.left.and.right"
            case .players: "person.2"
            case .saves: "icloud"
            }
        }
    }

    var live: LiveModel
    var library: GameLibrary
    /// Starts a game to join a lobby.
    var join: (Game, LiveLobby) -> Void
    @State private var tab = Tab.account

    var body: some View {
        VStack(spacing: 0) {
            if live.isDemo { demoBanner }
            if live.card != nil { tabs }
            switch live.card == nil ? .account : tab {
            case .account: AccountView(live: live)
            case .leaderboards: LeaderboardsView(live: live, library: library)
            case .lobbies: LobbiesView(live: live, library: library, join: join)
            case .players: RecentPlayersView(live: live)
            case .saves: CloudSavesView(live: live, library: library)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.backdrop.ignoresSafeArea())
        #if os(macOS)
        .frame(minWidth: 720)
        #endif
        .task { await live.refresh() }
    }

    private var demoBanner: some View {
        HStack {
            Label("Demo: these players are invented, and nothing leaves this device.", systemImage: "theatermasks")
                .lineLimit(1).minimumScaleFactor(0.7)
            Spacer()
            Button("End demo") {
                tab = .account
                Task { await live.endDemo() }
            }
        }
        .font(.footnote)
        .padding(.horizontal).padding(.vertical, 6)
        .background(Theme.emerald.opacity(0.16))
    }

    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Tab.allCases) { item in
                    Button { tab = item } label: {
                        Label(item.rawValue, systemImage: item.icon)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .foregroundStyle(tab == item ? Color.black : Color.primary)
                            .background(tab == item ? Theme.emerald : Theme.card, in: Capsule())
                            .overlay(Capsule().strokeBorder(Theme.line))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(tab == item ? .isSelected : [])
                }
            }
            .padding(.horizontal).padding(.vertical, 8)
        }
    }
}

/// Loads something from the server and shows it, or why it could not.
struct Loading<Value, Content: View>: View {
    /// Another key is about something else: what was there goes away.
    var key: String
    /// Another revision is the same thing again: what was there stays until the new answer.
    var revision = 0
    var every: Duration?
    var load: @MainActor () async throws -> Value
    @ViewBuilder var content: (Value) -> Content

    private struct Request: Equatable {
        var key: String
        var revision: Int
        var attempt: Int
    }

    @State private var value: (key: String, value: Value)?
    @State private var problem: String?
    @State private var attempt = 0

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if let problem {
                    VStack(spacing: 8) {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warning)
                        Button("Try again") { attempt += 1 }
                    }
                    .font(.footnote)
                }
                if let value, value.key == key {
                    content(value.value)
                } else if problem == nil {
                    ProgressView().padding(.top, 40)
                }
            }
            .frame(maxWidth: 720)
            .padding(.horizontal).padding(.bottom)
            .frame(maxWidth: .infinity)
        }
        .refreshable { await request() }
        .task(id: Request(key: key, revision: revision, attempt: attempt)) {
            await request()
            while let every, (try? await Task.sleep(for: every)) != nil {
                await request()
            }
        }
    }

    private func request() async {
        let asked = key
        do {
            let answer = try await load()
            guard !Task.isCancelled else { return }
            value = (asked, answer)
            problem = nil
        } catch {
            guard !Task.isCancelled else { return }
            problem = error.localizedDescription
        }
    }
}

/// What a list says when there is nothing in it.
struct EmptyNote: View {
    var icon: String
    var title: String
    var text: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 34)).foregroundStyle(Theme.emerald)
            Text(title).font(.headline)
            Text(text).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: 380)
        .padding(.vertical, 28)
        .frame(maxWidth: .infinity)
    }
}

/// A word with a symbol, for a state.
struct Badge: View {
    var text: String
    var icon: String
    var color: Color

    var body: some View {
        Label(text, systemImage: icon)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(color.opacity(0.14), in: Capsule())
            .fixedSize()
    }
}

extension Date {
    init(live seconds: Int) { self.init(timeIntervalSince1970: TimeInterval(seconds)) }
    /// "2 hours ago"
    var ago: String { formatted(.relative(presentation: .named)) }
}

/// A title by its number, with the best name there is for it.
struct TitleChoice: Identifiable, Hashable {
    var id: UInt32
    var name: String

    /// The titles in the library and those the player has achievements in.
    @MainActor
    static func all(_ library: GameLibrary, _ card: LiveGamerCard?) -> [TitleChoice] {
        var choices: [TitleChoice] = []
        func add(_ id: UInt32, _ name: String) {
            if id != 0, !choices.contains(where: { $0.id == id }) {
                choices.append(TitleChoice(id: id, name: name))
            }
        }
        // The name on a disc is better than that of an add-on.
        for game in library.games.filter({ !$0.isPackage }) { add(game.titleID, game.name) }
        for game in card?.recentGames ?? [] {
            if let id = UInt32(game.titleId, radix: 16) { add(id, game.titleName ?? game.titleId.uppercased()) }
        }
        for game in library.games.filter(\.isPackage) { add(game.titleID, game.name) }
        return choices
    }

    @MainActor
    static func name(_ id: UInt32, _ library: GameLibrary, _ card: LiveGamerCard?) -> String {
        all(library, card).first { $0.id == id }?.name ?? String(format: "%08X", id)
    }
}
