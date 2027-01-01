import SwiftUI
import XenonIOS

struct RecentPlayersView: View {
    var live: LiveModel
    @State private var adding: String?
    @State private var problem: String?

    var body: some View {
        Loading(key: "\(live.isDemo)") {
            try await live.connected().recentPlayers()
        } content: { players in
            if let problem { Text(problem).font(.footnote).foregroundStyle(Theme.warning) }
            RecentPlayerList(players: players, friends: Set(live.friends.map(\.xuid)), requested: Set(live.requested.map(\.xuid)),
                             adding: adding, add: add)
        }
        .padding(.top, 4)
    }

    private func add(_ player: LiveRecentPlayer) {
        adding = player.xuid
        Task {
            do {
                try await live.addFriend(code: player.friendCode)
                problem = nil
            } catch {
                problem = error.localizedDescription
            }
            adding = nil
        }
    }
}

struct RecentPlayerList: View {
    var players: [LiveRecentPlayer]
    var friends: Set<String> = []
    var requested: Set<String> = []
    var adding: String?
    var add: (LiveRecentPlayer) -> Void

    var body: some View {
        if players.isEmpty {
            EmptyNote(icon: "person.2", title: "Nobody yet", text: "Players you meet in a game appear here.")
        } else {
            VStack(spacing: 10) {
                ForEach(players) { row($0) }
            }
        }
    }

    private func row(_ player: LiveRecentPlayer) -> some View {
        HStack(spacing: 12) {
            Avatar(gamertag: player.gamertag, number: player.avatarId, size: 40)
                .overlay(alignment: .bottomTrailing) {
                    Circle().fill(player.online ? Theme.emerald : .gray).frame(width: 11)
                        .overlay(Circle().strokeBorder(Theme.card, lineWidth: 2)).offset(x: 3, y: 3)
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(player.gamertag).font(.headline).lineLimit(1)
                Text("\(player.titleName ?? player.titleId.uppercased()) · \(Date(live: player.metAt).ago)")
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            GamerscoreLabel(score: player.gamerscore).font(.footnote).foregroundStyle(.secondary)
            Group {
                if player.isFriend || friends.contains(player.xuid) {
                    Badge(text: "Friend", icon: "person.fill.checkmark", color: Theme.emerald)
                } else if requested.contains(player.xuid) {
                    Badge(text: "Requested", icon: "paperplane.fill", color: Theme.warning)
                } else if adding == player.xuid {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Add Friend", systemImage: "person.badge.plus") { add(player) }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                        .disabled(adding != nil)
                        .accessibilityLabel("Add \(player.gamertag) as a friend")
                }
            }
            .frame(minWidth: 116, alignment: .trailing)
        }
        .padding(12)
        .card()
    }
}
