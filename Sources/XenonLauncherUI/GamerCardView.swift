import SwiftUI
import XenonIOS

/// The player's account on a xenon-live server, or the way to get one.
struct LiveView: View {
    var live: LiveModel
    @State private var address = ""
    @State private var audience = ""
    @State private var code = ""
    @State private var problem: String?
    @State private var isChangingServer = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let card = live.card {
                    GamerCard(card: card)
                    friends
                }
                switch live.status {
                case .loading: ProgressView()
                case .failed(let message):
                    Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warning)
                    Button("Try again") { Task { await live.refresh() } }
                default: EmptyView()
                }
                if live.status == .notSetUp || isChangingServer {
                    setup
                } else {
                    Button("Change server") { isChangingServer = true }.font(.footnote)
                }
            }
            .padding()
        }
        .background(Theme.background)
        .task {
            address = live.address
            audience = live.audience
            await live.refresh()
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Connect to a xenon-live server").font(.headline)
            Text("Gamer card, achievements, friends and cloud saves live on a server that you or a friend runs. Your account is a key that is made on this device. There is no password.")
                .font(.footnote).foregroundStyle(.secondary)
            TextField("https://example.org/social", text: $address)
            TextField("Audience, if it is not the host name", text: $audience)
            Button("Connect") {
                Task {
                    await live.setServer(address: address, audience: audience)
                    isChangingServer = false
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(address.isEmpty)
        }
        .textFieldStyle(.roundedBorder)
        .autocorrectionDisabled()
        #if os(iOS)
        .textInputAutocapitalization(.never)
        .keyboardType(.URL)
        #endif
        .padding(16)
        .card()
    }

    private var friends: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Friends").font(.headline)
            ForEach(live.friends) { friend in
                HStack {
                    Circle().fill(friend.online ? Theme.emerald : .gray).frame(width: 9)
                    Text(friend.gamertag)
                    Spacer()
                    Text(friend.presence?.richPresence ?? friend.status.capitalized)
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            HStack {
                TextField("Friend code", text: $code).textFieldStyle(.roundedBorder).autocorrectionDisabled()
                Button("Add") {
                    Task {
                        do {
                            try await live.addFriend(code: code)
                            code = ""
                            problem = nil
                        } catch {
                            problem = error.localizedDescription
                        }
                    }
                }
                .disabled(code.isEmpty)
            }
            if let problem { Text(problem).font(.footnote).foregroundStyle(Theme.warning) }
        }
        .padding(16)
        .card()
    }
}

struct GamerCard: View {
    var card: LiveGamerCard

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Text(card.gamertag.prefix(1).uppercased())
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 64, height: 64)
                    .background(Color(hue: Double(card.avatarId % 256) / 256, saturation: 0.55, brightness: 0.6),
                                in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 4) {
                    Text(card.gamertag).font(.title3.bold())
                    if !card.motto.isEmpty { Text(card.motto).font(.subheadline).foregroundStyle(.secondary) }
                    Text(card.friendCode).font(.footnote.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer(minLength: 0)
                GamerscoreLabel(score: card.gamerscore).foregroundStyle(Theme.emerald)
            }
            if !card.recentGames.isEmpty {
                Divider()
                ForEach(card.recentGames.prefix(4)) { game in
                    HStack {
                        Text(game.titleName ?? game.titleId.uppercased()).lineLimit(1)
                        Spacer()
                        Text("^[\(game.unlockedCount) achievement](inflect: true)").foregroundStyle(.secondary)
                        GamerscoreLabel(score: game.gamerscore)
                    }
                    .font(.footnote)
                }
            }
        }
        .padding(16)
        .card()
    }
}
