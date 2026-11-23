import SwiftUI
import UIKit

struct PairingView: View {
  @EnvironmentObject var client: MacClient
  @StateObject private var discovery = Discovery()
  @State private var primary = ""
  @State private var reserve = ""
  @State private var options = false
  @State private var busy = false
  @State private var portText = ""
  var body: some View {
    NavigationStack {
      Form {
        Section {
          VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "macbook.and.iphone").font(.system(size: 42)).foregroundStyle(Color.accentColor)
            Text("Your Mac. Within reach.").font(.title2.bold())
            Text(
              "Enter your Mac’s address or choose a nearby Mac. Compare the pairing code and approve on your Mac."
            ).foregroundStyle(.secondary)
          }.padding(.vertical)
        }
        Section("Connection") {
          TextField("Primary IP or hostname", text: $primary).accessibilityIdentifier("pair.primary")
            .textInputAutocapitalization(.never).autocorrectionDisabled()
          TextField("Reserve IP (optional)", text: $reserve).accessibilityIdentifier("pair.reserve")
            .textInputAutocapitalization(.never).autocorrectionDisabled()
          DisclosureGroup("Advanced", isExpanded: $options) {
            TextField("HTTPS port", text: $portText).accessibilityIdentifier("pair.port")
              .keyboardType(.asciiCapableNumberPad)
            if client.paired {
              LabeledContent("Certificate fingerprint", value: client.config.fingerprint)
                .font(.caption.monospaced()).textSelection(.enabled)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Certificate fingerprint")
                .accessibilityIdentifier("pair.fingerprint")
                .accessibilityValue(client.config.fingerprint)
            }
          }
        }
        if !discovery.hosts.isEmpty {
          Section("Nearby Macs") {
            ForEach(discovery.hosts) { host in
              Button(host.address) {
                primary = host.address
                portText = String(host.port)
              }
            }
          }
        }
        if !client.pairingCode.isEmpty {
          Section("Approve on your Mac") {
            Text(client.pairingCode).font(.system(size: 40, weight: .semibold, design: .monospaced))
            Text("Compare this code with the Mac authorization window, then approve on both devices.")
            Button("Codes match") { client.pairingCodeConfirmed = true }
              .disabled(client.pairingCodeConfirmed)
          }
        }
        if !client.error.isEmpty { Section { Text(client.error).foregroundStyle(.orange) } }
        Section {
          if client.paired {
            Button("Save & reconnect") {
              guard let port = Int(portText), (1...65535).contains(port) else { return }
              client.config.primary = primary.trimmingCharacters(in: .whitespacesAndNewlines)
              client.config.reserve = reserve.trimmingCharacters(in: .whitespacesAndNewlines)
              client.config.port = port
              client.saveConfig()
              client.resume()
            }.disabled(!validAddress)
            Button("Forget this Mac", role: .destructive) { client.forget() }
          } else {
            Button(busy ? "Waiting for approval…" : "Pair with Mac") {
              guard let port = Int(portText) else { return }
              busy = true
              Task {
                defer { busy = false }
                await client.pair(name: UIDevice.current.name, primary: primary, reserve: reserve, port: port)
              }
            }.disabled(busy || !validAddress)
          }
        }
      }.navigationTitle("Connect").onAppear {
        primary = client.config.primary
        reserve = client.config.reserve
        portText = String(client.config.port)
        discovery.start()
      }.onDisappear { discovery.stop() }
    }
  }
  private var validAddress: Bool {
    !primary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && (1...65535).contains(Int(portText) ?? 0)
  }

}
