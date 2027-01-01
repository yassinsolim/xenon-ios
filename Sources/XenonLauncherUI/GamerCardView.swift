import SwiftUI
import XenonIOS

/// The player's card and friends, or the way to get an account.
struct AccountView: View {
    var live: LiveModel
    @State private var address = ""
    @State private var audience = ""
    @State private var code = ""
    @State private var problem: String?
    @State private var isChangingServer = false
    @State private var isStartingDemo = false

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
                if live.isDemo {
                    EmptyView() // ended above, where it says that this is a demo
                } else if live.status == .notSetUp || isChangingServer {
                    setup
                } else {
                    Button("Change server") { isChangingServer = true }.font(.footnote)
                }
            }
            .padding()
        }
        .onAppear {
            address = live.address
            audience = live.audience
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Connect to a xenon-live server").font(.headline)
            Text("Gamer card, achievements, friends and cloud saves live on a server that you or a friend runs. Your account is a key that is made on this device. There is no password.")
                .font(.footnote).foregroundStyle(.secondary)
            TextField("https://example.org/social", text: $address)
            TextField("Audience, if it is not the host name", text: $audience)
            HStack {
                Button("Connect") {
                    Task {
                        await live.setServer(address: address, audience: audience)
                        isChangingServer = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(address.isEmpty)
                Spacer()
                Button("Look at a demo") {
                    isStartingDemo = true
                    Task {
                        do {
                            try await live.startDemo()
                            isChangingServer = false
                            problem = nil
                        } catch {
                            problem = error.localizedDescription
                        }
                        isStartingDemo = false
                    }
                }
                .buttonStyle(.bordered)
                .disabled(isStartingDemo)
            }
            if let problem { Text(problem).font(.footnote).foregroundStyle(Theme.warning) }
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
                Avatar(gamertag: card.gamertag, number: card.avatarId, size: 64)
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

/// A square with the first letter, in a colour that belongs to the avatar's number.
struct Avatar: View {
    var gamertag: String
    var number: Int
    var size: CGFloat

    var body: some View {
        Text(gamertag.prefix(1).uppercased())
            .font(.system(size: size * 0.47, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color(hue: Double(abs(number % 256)) / 256, saturation: 0.55, brightness: 0.6),
                        in: RoundedRectangle(cornerRadius: size * 0.19))
            .accessibilityHidden(true)
    }
}
