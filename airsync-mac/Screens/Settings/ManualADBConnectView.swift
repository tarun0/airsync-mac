//
//  ManualADBConnectView.swift
//  airsync-mac
//

import SwiftUI

struct ManualADBConnectView: View {
    @ObservedObject var appState = AppState.shared
    @State private var address: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Manual wireless ADB", systemImage: "network")
                .font(.subheadline)
                .bold()

            HStack(spacing: 8) {
                TextField("192.168.1.42:5555", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        connect(address)
                    }

                GlassButtonView(
                    label: appState.adbConnecting ? "Connecting..." : "Connect",
                    systemImage: appState.adbConnecting ? "hourglass" : "bolt.horizontal",
                    size: .regular,
                    isLoading: appState.adbConnecting,
                    action: {
                        connect(address)
                    }
                )
                .disabled(appState.adbConnecting)
            }

            if !appState.manualADBAddresses.isEmpty {
                VStack(spacing: 6) {
                    ForEach(appState.manualADBAddresses, id: \.self) { savedAddress in
                        HStack(spacing: 8) {
                            Image(systemName: "wifi")
                                .foregroundStyle(.secondary)
                            Text(savedAddress)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                            Spacer()
                            Button("Connect") {
                                address = savedAddress
                                connect(savedAddress)
                            }
                            .buttonStyle(.borderless)
                            .disabled(appState.adbConnecting)

                            Button(role: .destructive) {
                                appState.removeManualADBAddress(savedAddress)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }

            Text("Bypasses device-reported ADB ports and mDNS. Useful when wireless debugging is disabled and adbd was started manually. Port defaults to 5555.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear {
            if address.isEmpty, let first = appState.manualADBAddresses.first {
                address = first
            }
            ADBConnector.adoptExistingWirelessConnection(preferredIP: appState.device?.ipAddress)
        }
    }

    private func connect(_ rawAddress: String) {
        let trimmed = rawAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        AppState.shared.adbConnectionResult = ""
        ADBConnector.connectManually(address: trimmed)
    }
}
