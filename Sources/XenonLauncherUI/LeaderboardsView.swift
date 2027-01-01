import SwiftUI
import XenonIOS

struct LeaderboardsView: View {
    var live: LiveModel
    var library: GameLibrary
    @State private var title: TitleChoice?
    @State private var board: TitleBoard?
    @State private var friendsOnly = false
    @State private var isTyping = false
    @State private var typed = ""

    var body: some View {
        VStack(spacing: 8) {
            choices
            if let title, let board {
                Loading(key: "\(title.id) \(board.id) \(friendsOnly)") {
                    try await live.connected().leaderboard(title: title.id, board: board.id,
                                                           scope: friendsOnly ? .friends : .global, limit: 100)
                } content: { table in
                    LeaderboardTable(table: table, me: live.card?.xuid)
                }
            } else if title == nil {
                EmptyNote(icon: "trophy", title: "No titles yet", text: "Add a game to the library to see its leaderboards.")
            } else {
                EmptyNote(icon: "trophy", title: "No leaderboard chosen",
                          text: "This title's port names none. If you know the ID of one, choose “Other…”.")
            }
        }
        .onAppear {
            if title == nil { chooseFirst() }
        }
        .alert("Leaderboard", isPresented: $isTyping) {
            TextField("lap.harbor", text: $typed)
                .autocorrectionDisabled()
            Button("Show") {
                let id = typed.trimmingCharacters(in: .whitespaces).lowercased()
                if !id.isEmpty { board = TitleBoard(id: id, name: id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The ID the title uses for it on the server.")
        }
    }

    private var choices: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(TitleChoice.all(library, live.card)) { item in
                    Button(item.name) { choose(item) }
                }
            } label: {
                choiceLabel(title?.name ?? "Title", "gamecontroller")
            }
            .accessibilityLabel("Title: \(title?.name ?? "none")")
            Menu {
                if let title {
                    ForEach(live.boards(of: title.id)) { item in
                        Button(item.name) { board = item }
                    }
                }
                Button("Other…") { isTyping = true }
            } label: {
                choiceLabel(board?.name ?? "Leaderboard", "list.number")
            }
            .disabled(title == nil)
            .accessibilityLabel("Leaderboard: \(board?.name ?? "none")")
            Spacer(minLength: 0)
            Toggle("Friends only", isOn: $friendsOnly).toggleStyle(.button).lineLimit(1).fixedSize()
        }
        .font(.subheadline)
        .frame(maxWidth: 720)
        .padding(.horizontal)
    }

    private func choiceLabel(_ text: String, _ icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(text).lineLimit(1)
            Image(systemName: "chevron.up.chevron.down").font(.caption2)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 9))
    }

    /// A title with leaderboards to choose from, if there is one.
    private func chooseFirst() {
        let titles = TitleChoice.all(library, live.card)
        choose(titles.first { !live.boards(of: $0.id).isEmpty } ?? titles.first)
    }

    private func choose(_ title: TitleChoice?) {
        self.title = title
        board = title.flatMap { live.boards(of: $0.id).first }
    }
}

struct LeaderboardTable: View {
    var table: LiveLeaderboard
    /// The player's XUID, whose row stands out.
    var me: String?

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                if table.scope == "friends" {
                    Text("You and your friends")
                } else if let rank = table.myRank {
                    Label("Your rank: \(rank) of \(table.totalEntries)", systemImage: "person.fill").foregroundStyle(Theme.emerald)
                } else {
                    Text("^[\(table.totalEntries) player](inflect: true). You have no score here yet.")
                }
                Spacer()
                if let mode = table.mode { Text(mode == .bestLow ? "Lowest first" : "Highest first").foregroundStyle(.secondary) }
            }
            .font(.footnote)
            if table.entries.isEmpty {
                EmptyNote(icon: "trophy", title: "No scores yet", text: "The first score can be yours.")
            } else {
                VStack(spacing: 0) {
                    ForEach(table.entries) { entry in
                        row(entry)
                        if entry.id != table.entries.last?.id { Divider().overlay(Theme.line) }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .card()
                if table.scope == "global", table.entries.count < table.totalEntries {
                    Text("The first \(table.entries.count) of \(table.totalEntries)").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func row(_ entry: LiveLeaderboard.Entry) -> some View {
        let isMe = entry.xuid == me
        return HStack(spacing: 12) {
            Text(entry.rank, format: .number)
                .font(.headline.monospacedDigit())
                .foregroundStyle(medal(entry.rank))
                .frame(minWidth: 34, alignment: .trailing)
            Avatar(gamertag: entry.gamertag, number: entry.avatarId, size: 32)
            Text(entry.gamertag).fontWeight(isMe ? .bold : .regular).lineLimit(1)
            if isMe { Text("You").font(.caption.bold()).foregroundStyle(Theme.emerald) }
            Spacer(minLength: 8)
            Text(entry.score, format: .number).monospacedDigit().fontWeight(.semibold)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(isMe ? Theme.emerald.opacity(0.18) : .clear)
        .accessibilityElement(children: .combine)
    }

    private func medal(_ rank: Int) -> Color {
        switch rank {
        case 1: Color(red: 1, green: 0.82, blue: 0.3)
        case 2: Color(red: 0.78, green: 0.82, blue: 0.86)
        case 3: Color(red: 0.85, green: 0.58, blue: 0.36)
        default: .secondary
        }
    }
}
