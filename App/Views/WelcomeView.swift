import HelioProtocol
import SwiftUI

struct WelcomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                Spacer()
                Text("Your Helio Strap,\nwithout the cloud").font(.largeTitle.bold())
                Text("Recovery, effort and sleep, worked out on this iPhone from what your strap records. No account, no server, no tracking.")
                    .foregroundStyle(Theme.secondary)
                Spacer()
                NavigationLink("Connect my strap") { KeyView() }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                Button("Look around with sample data") { Task { await model.showSample() } }
                Text("Not a medical device, and not made by or connected to Amazfit, Zepp Health or WHOOP.")
                    .font(.footnote).foregroundStyle(Theme.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
            .background(Theme.background)
        }
    }
}

/// Asks for the auth key, for the first setup and for changing it later.
struct KeyView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        Form {
            Section {
                SecureField("Auth key", text: $text).textInputAutocapitalization(.never).autocorrectionDisabled().font(.body.monospaced())
                PasteButton(payloadType: String.self) { strings in
                    let pasted = strings.first ?? ""
                    Task { @MainActor in text = pasted.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
                Button("Connect") {
                    model.useStrap(key: AuthKey(text))
                    dismiss()
                }
                .disabled(AuthKey(text) == nil)
            } header: {
                Text("Auth key")
            } footer: {
                Text(text.isEmpty || AuthKey(text) != nil
                    ? "32 letters and digits, 0–9 and a–f. It's kept in this iPhone's Keychain."
                    : "That isn't an auth key yet: it should be 32 letters and digits, 0–9 and a–f.")
            }
            Section("How to get it") {
                Text("Your strap got this key when you paired it in Zepp. It only answers apps that know it.")
                Text("1. Pair the strap in Zepp once, if you haven't.")
                Text("2. On a computer, get the key from your own Zepp account with huami-token.")
                Link("Open Gadgetbridge's guide", destination: URL(string: "https://gadgetbridge.org/basics/pairing/huami-xiaomi-server/")!)
                Text("3. Close Zepp while you use this app: the strap talks to one app at a time.")
                Text("Don't remove the strap in Zepp or reset it. That makes a new key, and this one stops working.").bold()
            }
            Section {
                Button("Use heart rate only") {
                    model.useStrap(key: nil)
                    dismiss()
                }
            } header: {
                Text("No key?")
            } footer: {
                Text("Turn on Heart Rate Push in Zepp: Device › Helio Strap › Health Monitoring. You'll get live heart rate and zones, but no history or scores.")
            }
        }
        .navigationTitle("Connect your strap")
        .navigationBarTitleDisplayMode(.inline)
    }
}
