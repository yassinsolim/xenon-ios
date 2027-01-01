import SwiftUI
import XenonIOS

/// The whole launcher. An app's main file is `XenonLauncherApp.main()`, and its ports register themselves before that.
public struct XenonLauncherApp: App {
    public init() {}

    public var body: some Scene {
        WindowGroup {
            LauncherView()
            #if os(macOS)
                .frame(minWidth: 760, minHeight: 460)
            #endif
        }
    }
}

public struct LauncherView: View {
    @State private var library = GameLibrary()
    @State private var store = SettingsStore()
    @State private var live = LiveModel()
    @State private var playing: PlayModel?
    @State private var problem: String?

    public init() {}

    public var body: some View {
        Group {
            if let playing {
                GameScreen(play: playing, store: store) { self.playing = nil }
            } else {
                LibraryView(library: library, live: live, store: store, play: play)
            }
        }
        .task {
            await live.refresh()
            await live.sync(library)
        }
        .alert("The title cannot start", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
            Button("OK") {}
        } message: {
            Text(problem ?? "")
        }
    }

    private func play(_ game: Game, joining lobby: LiveLobby?) {
        do {
            playing = try PlayModel(game: game, joining: lobby, library: library, live: live, settings: store.settings)
        } catch {
            problem = error.localizedDescription
        }
    }
}
