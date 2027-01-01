import SwiftUI
import XenonIOS

struct SettingsView: View {
    @Bindable var store: SettingsStore
    @State private var isEditingTouch = false

    var body: some View {
        Form {
            Section("Performance") {
                Picker("Power mode", selection: $store.settings.powerMode) {
                    ForEach(PowerMode.allCases) { Text($0.title).tag($0) }
                }
                Text(store.settings.powerMode.detail + " A hot device always runs slower until it has cooled down.")
                    .font(.footnote).foregroundStyle(.secondary)
                slider("Resolution", $store.settings.resolutionScale, 0.5...3, step: 0.25) {
                    "\(Int(($0 * 720 / 8).rounded()) * 8)p"
                }
                Toggle("Show performance", isOn: $store.settings.showsHUD)
            }
            Section("Picture") {
                Picker("Aspect", selection: $store.settings.aspectMode) {
                    ForEach(AspectMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(aspectDetail).font(.footnote).foregroundStyle(.secondary)
                Toggle("HDR", isOn: $store.settings.hdr)
                slider("Sharpness", $store.settings.sharpness, 0...1, format: percent)
                slider("CRT filter", $store.settings.crt, 0...1, format: percent)
            }
            Section("Controller") {
                slider("Left stick deadzone", $store.settings.leftDeadzone, 0...0.4, format: percent)
                slider("Right stick deadzone", $store.settings.rightDeadzone, 0...0.4, format: percent)
                slider("Aiming sensitivity", $store.settings.adsSensitivity, 0.2...1.5, format: percent)
                slider("Rumble", $store.settings.rumble, 0...1, format: percent)
            }
            #if os(iOS)
            Section("Gyro aiming") {
                Picker("Use the gyro", selection: $store.settings.gyro.activation) {
                    ForEach(GyroSettings.Activation.allCases) { Text($0.title).tag($0) }
                }
                if store.settings.gyro.activation != .off {
                    slider("Horizontal", $store.settings.gyro.sensitivityX, 0.1...4, format: percent)
                    slider("Vertical", $store.settings.gyro.sensitivityY, 0.1...4, format: percent)
                    Toggle("Invert horizontal", isOn: $store.settings.gyro.invertX)
                    Toggle("Invert vertical", isOn: $store.settings.gyro.invertY)
                }
            }
            Section("Touch") {
                Button("Edit touch controls") { isEditingTouch = true }
            }
            #endif
            Section {
                Button("Reset all settings", role: .destructive) { store.settings = XenonSettings() }
            }
        }
        .formStyle(.grouped)
        #if os(iOS)
        .fullScreenCover(isPresented: $isEditingTouch) {
            TouchLayoutEditor(layout: $store.settings.touchLayout) { isEditingTouch = false }
                .ignoresSafeArea()
                .preferredColorScheme(.dark)
        }
        #endif
    }

    private var aspectDetail: String {
        switch store.settings.aspectMode {
        case .fit: "All of the 16:9 picture, with bars beside or above it."
        case .fill: "Fills the display and cuts off what does not fit."
        case .ultrawide: "Shows more at the sides on a wide display, in titles whose port supports it. Starts with the next launch."
        }
    }

    private func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(0))) }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double = 0.01,
                        format: @escaping (Double) -> String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value.wrappedValue)).foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: value, in: range, step: step) { Text(title) }.labelsHidden()
        }
    }
}
