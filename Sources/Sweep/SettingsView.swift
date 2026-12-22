import SwiftUI
import SweepCore

/// Cmd+comma.
struct SettingsView: View {
    let model: AppModel
    @AppStorage(Prefs.order) private var order = "biggest"
    @AppStorage(Prefs.autoplay) private var autoplay = false
    @AppStorage(Prefs.sounds) private var sounds = true
    @State private var remembered = 0

    var body: some View {
        Form {
            Toggle("Sound effects", isOn: $sounds)
            Toggle("Play videos automatically", isOn: $autoplay)
            Picker("Start with", selection: $order) { ForEach(Order.allCases, id: \.rawValue) { Text(label($0)).tag($0.rawValue) } }
            LabeledContent("Kept: \(itemsText(remembered))") {
                Button("Show Again") { model.showKept(); remembered = model.remembered }.disabled(remembered == 0)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 380)
        .fixedSize(horizontal: false, vertical: true)
        .navigationTitle("Settings")
        .onAppear { remembered = model.remembered }
    }
}
