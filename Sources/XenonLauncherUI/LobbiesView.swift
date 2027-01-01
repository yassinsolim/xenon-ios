import SwiftUI
import XenonIOS

struct LobbiesView: View {
    var live: LiveModel
    var library: GameLibrary
    var join: (Game, LiveLobby) -> Void
    @State private var joinableOnly = false
    @State private var copied: String?

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text("Public lobbies, newest first").foregroundStyle(.secondary)
                Spacer()
                Toggle("With room only", isOn: $joinableOnly).toggleStyle(.button)
            }
            .font(.footnote)
            .frame(maxWidth: 720)
            .padding(.horizontal)
            // A server drops a lobby 45 seconds after its host went away.
            Loading(key: "\(live.isDemo) \(joinableOnly)", every: .seconds(15)) {
                try await live.connected().lobbies(joinableOnly: joinableOnly).filter { !joinableOnly || $0.hasRoom }
            } content: { lobbies in
                LobbyList(lobbies: lobbies, copied: copied, obstacle: obstacle, copy: copy) { lobby in
                    if let game = game(for: lobby) { join(game, lobby) }
                }
            }
        }
    }

    private func game(for lobby: LiveLobby) -> Game? {
        let games = library.games.filter { $0.titleID == UInt32(lobby.titleId, radix: 16) && $0.port != nil }
        return games.first { !$0.isPackage } ?? games.first
    }

    /// Why the lobby cannot be joined from here.
    private func obstacle(_ lobby: LiveLobby) -> String? {
        if !lobby.joinable { return "Closed" }
        if !lobby.hasRoom { return "Full" }
        if live.isDemo { return "Demo" }
        return game(for: lobby) == nil ? "Not in your library" : nil
    }

    private func copy(_ lobby: LiveLobby) {
        #if os(iOS)
        UIPasteboard.general.string = lobby.lobbyCode
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lobby.lobbyCode, forType: .string)
        #endif
        copied = lobby.id
    }
}

extension LiveLobby {
    var hasRoom: Bool { players < maxPlayers }
}

struct LobbyList: View {
    var lobbies: [LiveLobby]
    var copied: String?
    var obstacle: (LiveLobby) -> String?
    var copy: (LiveLobby) -> Void
    var join: (LiveLobby) -> Void

    var body: some View {
        if lobbies.isEmpty {
            EmptyNote(icon: "dot.radiowaves.left.and.right", title: "Nobody is waiting",
                      text: "Lobbies that players open in their games appear here.")
        } else {
            VStack(spacing: 10) {
                ForEach(lobbies) { row($0) }
            }
        }
    }

    private func row(_ lobby: LiveLobby) -> some View {
        HStack(spacing: 12) {
            Avatar(gamertag: lobby.host.gamertag, number: lobby.hostAvatarId ?? 0, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(lobby.host.gamertag).font(.headline).lineLimit(1)
                Text([lobby.titleName ?? lobby.titleId.uppercased(), lobby.mode, lobby.map].compactMap { $0 }.joined(separator: " · "))
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                if let label = lobby.label, !label.isEmpty { Text(label).font(.footnote).lineLimit(1) }
            }
            Spacer(minLength: 8)
            Label("\(lobby.players)/\(lobby.maxPlayers)", systemImage: "person.fill")
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(lobby.hasRoom && lobby.joinable ? Theme.emerald : .secondary)
                .accessibilityLabel("\(lobby.players) of \(lobby.maxPlayers) players")
            Button(copied == lobby.id ? "Copied" : lobby.lobbyCode, systemImage: copied == lobby.id ? "checkmark" : "doc.on.doc") {
                copy(lobby)
            }
            .buttonStyle(.bordered).monospaced()
            .accessibilityLabel(copied == lobby.id ? "Copied \(lobby.lobbyCode)" : "Copy code \(lobby.lobbyCode)")
            let obstacle = obstacle(lobby)
            VStack(spacing: 2) {
                Button("Join") { join(lobby) }.buttonStyle(.borderedProminent).disabled(obstacle != nil)
                if let obstacle { Text(obstacle).font(.caption2).foregroundStyle(.secondary) }
            }
            .frame(minWidth: 64)
        }
        .controlSize(.small)
        .padding(12)
        .card()
    }
}
