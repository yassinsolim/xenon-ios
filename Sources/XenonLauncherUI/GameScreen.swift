import MetalKit
import SwiftUI
import XenonIOS

/// A running title with everything that lies over it.
struct GameScreen: View {
    @Bindable var play: PlayModel
    @Bindable var store: SettingsStore
    var leave: () -> Void
    @State private var sheet: Sheet?
    @State private var isEditingTouch = false

    private enum Sheet: Identifiable {
        case settings
        var id: Self { self }
    }

    var body: some View {
        ZStack {
            Color.black
            MetalView { play.start(view: $0) }
            #if os(iOS)
            if !isEditingTouch {
                TouchOverlay(layout: store.settings.touchLayout, isVisible: !play.isUsingController) { play.gamepads.touch = $0 }
            }
            #endif
            if store.settings.showsHUD {
                Movable(position: $store.settings.hudPosition) { PerformanceHUD(performance: play.performance) }
            }
            if let toast = play.toast {
                AchievementToast(achievement: toast)
                    .id(toast.id)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 28)
                    .allowsHitTesting(false)
            }
            if isEditingTouch {
                TouchLayoutEditor(layout: $store.settings.touchLayout) { isEditingTouch = false }
            } else {
                menuButton
            }
            if play.isPausedMenuShown { menu }
            if let end { ending(end) }
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .tint(Theme.emerald)
        .animation(.easeOut(duration: 0.3), value: play.toast)
        .onChange(of: store.settings) { play.apply(store.settings) }
        .onDisappear { play.close() }
        .sheet(item: $sheet) { _ in
            SettingsView(store: store).sheetStyle("Settings") { sheet = nil }
        }
        #if os(iOS)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)
        #endif
    }

    private var menuButton: some View {
        Button { play.isPausedMenuShown.toggle() } label: {
            Image(systemName: "line.3.horizontal").font(.system(size: 15, weight: .bold))
                .frame(width: 44, height: 32)
                .background(.black.opacity(0.5), in: Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.8))
        .keyboardShortcut(.escape, modifiers: [])
        .accessibilityLabel("Menu")
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, store.settings.hudPosition.y < 0.2 ? 56 : 12)
    }

    private var menu: some View {
        ZStack {
            Color.black.opacity(0.6).onTapGesture { play.isPausedMenuShown = false }
            VStack(spacing: 12) {
                Text(play.game.name).font(.headline).lineLimit(2).multilineTextAlignment(.center)
                // The title itself goes on: only it knows how to pause.
                MenuButton("Back to the game", "play.fill") { play.isPausedMenuShown = false }
                MenuButton("Settings", "slider.horizontal.3") { sheet = .settings }
                MenuButton("Touch controls", "hand.draw") {
                    play.isPausedMenuShown = false
                    isEditingTouch = true
                }
                MenuButton("Quit", "xmark") {
                    play.isPausedMenuShown = false
                    play.session.requestStop()
                }
            }
            .padding(20)
            .frame(width: 300)
            .card()
        }
    }

    private var end: String? {
        if let failure = play.failure {
            return failure
        }
        if case .ended(let code) = play.session.phase {
            return code == 0 ? "" : "The title stopped with error \(code)."
        }
        return nil
    }

    @ViewBuilder
    private func ending(_ message: String) -> some View {
        if message.isEmpty {
            Color.black.onAppear(perform: leave)
        } else {
            ZStack {
                Color.black.opacity(0.85)
                VStack(spacing: 16) {
                    Text(message).multilineTextAlignment(.center)
                    Button("Back to the library", action: leave).buttonStyle(.borderedProminent)
                }
                .padding(24).frame(maxWidth: 420).card()
            }
        }
    }
}

private struct MenuButton: View {
    var title: String
    var symbol: String
    var action: () -> Void

    init(_ title: String, _ symbol: String, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
        }
        .buttonStyle(.bordered)
    }
}

/// An MTKView that says when it is on the screen and has its size.
private struct MetalView {
    var onReady: (MTKView) -> Void

    final class View: MTKView {
        var onReady: ((MTKView) -> Void)?

        private func reportIfReady() {
            guard window != nil, bounds.width > 0, bounds.height > 0, let onReady else { return }
            self.onReady = nil
            // After the layout pass, when the drawable has its size too.
            DispatchQueue.main.async { onReady(self) }
        }

        #if os(iOS)
        override func layoutSubviews() {
            super.layoutSubviews()
            reportIfReady()
        }
        #else
        override func layout() {
            super.layout()
            reportIfReady()
        }
        #endif
    }

    @MainActor
    private func make() -> View {
        let view = View(frame: .zero, device: nil)
        view.isPaused = true
        view.onReady = onReady
        return view
    }
}

#if os(iOS)
extension MetalView: UIViewRepresentable {
    func makeUIView(context: Context) -> View { make() }
    func updateUIView(_ view: View, context: Context) {}
}
#else
extension MetalView: NSViewRepresentable {
    func makeNSView(context: Context) -> View { make() }
    func updateNSView(_ view: View, context: Context) {}
}
#endif
