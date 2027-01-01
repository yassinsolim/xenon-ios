import SwiftUI

enum Theme {
    static let emerald = Color(red: 0.16, green: 0.78, blue: 0.42)
    static let background = Color(red: 0.04, green: 0.055, blue: 0.05)
    static let card = Color(red: 0.09, green: 0.115, blue: 0.105)
    static let line = Color.white.opacity(0.08)
    static let warning = Color(red: 1, green: 0.7, blue: 0.25)
    static let danger = Color(red: 1, green: 0.38, blue: 0.33)

    static let backdrop = ZStack {
        background
        RadialGradient(colors: [emerald.opacity(0.22), .clear], center: .topLeading, startRadius: 0, endRadius: 620)
    }
}

/// The coin in front of a Gamerscore.
struct GamerscoreLabel: View {
    var score: Int

    var body: some View {
        HStack(spacing: 5) {
            Text("G")
                .font(.system(size: 11, weight: .heavy, design: .rounded))
                .frame(width: 18, height: 18)
                .overlay(Circle().strokeBorder(lineWidth: 1.5))
            Text(score, format: .number).monospacedDigit().fontWeight(.semibold)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(score) Gamerscore")
    }
}

struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line))
    }
}

extension View {
    func card() -> some View { modifier(CardBackground()) }

    /// A sheet that looks the same on a phone and on a Mac.
    func sheetStyle(_ title: String, close: @escaping () -> Void) -> some View {
        NavigationStack {
            self
                .navigationTitle(title)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done", action: close) }
                }
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 560)
        #endif
        .preferredColorScheme(.dark)
        .tint(Theme.emerald)
    }
}
