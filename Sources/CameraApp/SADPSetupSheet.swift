import SwiftUI

struct SADPSetupSheet: View {
    let target: DiscoveredHikvisionDevice
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var password = ""
    @State private var confirmation = ""
    @State private var useDHCP: Bool
    @State private var address: String
    @State private var subnetMask: String
    @State private var gateway: String
    @State private var busy: String?
    @State private var feedback: String?
    @State private var hasError = false
    @State private var pending: SADPSetup.Change?

    init(target: DiscoveredHikvisionDevice, state: AppState) {
        self.target = target
        self.state = state
        let device = target.device
        _useDHCP = State(initialValue: device.network.dhcp == true || !target.hasLocalAddress || device.activation == .inactive)
        _address = State(initialValue: device.address ?? "")
        _subnetMask = State(initialValue: device.network.subnetMask ?? "")
        _gateway = State(initialValue: device.network.gateway ?? "")
    }

    private var current: DiscoveredHikvisionDevice? {
        state.discoveredHikvisionDevices.first { $0.device.isSameDevice(as: target.device) }
    }

    private var addressing: SADPAddressing? {
        if useDHCP { return .dhcp }
        return SADPStaticAddress(address: trimmed(address), subnetMask: trimmed(subnetMask),
                                 gateway: trimmed(gateway)).map(SADPAddressing.manual)
    }

    var body: some View {
        let device = current?.device ?? target.device
        VStack(alignment: .leading, spacing: 16) {
            Text("Hikvision Device Setup").font(.title2.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
                detail("Model", device.model)
                detail("Serial number", device.serialNumber ?? device.id)
                detail("IPv4 address", device.address ?? "Unassigned")
                detail("Status", current == nil ? "Device did not reply" : device.activation.title)
            }
            Divider()
            if current?.device.activation == .inactive {
                activationFields
            } else if current?.device.activation == .active {
                if device.network.supportsEncryptedUpdates {
                    networkFields
                } else {
                    Text("This device did not report support for encrypted LAN network setup.")
                        .foregroundStyle(.secondary)
                }
            }

            if let busy {
                ProgressView(busy).controlSize(.small)
            } else if let feedback {
                Label(feedback, systemImage: hasError ? "exclamationmark.circle" : "info.circle")
                    .font(.callout)
                    .foregroundStyle(hasError ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.updatesFrequently)
            }

            HStack(spacing: 10) {
                Button("Check Status", action: checkStatus)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if current?.device.activation == .inactive {
                    Button("Activate") { apply(.activate) }
                        .buttonStyle(.borderedProminent)
                        .disabled(pending != nil || !SADPSetupCrypto.acceptsNewPassword(password) || password != confirmation)
                } else if let current, current.device.activation == .active, device.network.supportsEncryptedUpdates {
                    Button("Apply Network Settings") {
                        if let addressing { apply(.network(addressing)) }
                    }
                        .buttonStyle(.borderedProminent)
                        .disabled(pending != nil || password.isEmpty || addressing.map { $0.matches(current.device) } != false)
                }
            }
            .controlSize(.large)
            .disabled(busy != nil || state.isDiscovering)
        }
        .padding(24)
        .frame(width: 550)
        .interactiveDismissDisabled(busy != nil)
        .onDisappear {
            password = ""
            confirmation = ""
        }
    }

    private var activationFields: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Set the administrator password").font(.headline)
            SecureField("New administrator password", text: $password)
            SecureField("Confirm administrator password", text: $confirmation)
            Text(confirmation.isEmpty || confirmation == password
                 ? "Use 8–16 characters with a mix of letters, numbers, and symbols."
                 : "The passwords must match.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .disabled(busy != nil)
    }

    private var networkFields: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Network settings").font(.headline)
            Picker("IPv4 assignment", selection: $useDHCP) {
                Text("DHCP").tag(true)
                Text("Static IPv4").tag(false)
            }
            .pickerStyle(.segmented)

            if useDHCP {
                Text("The camera receives its address from your router.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    addressField("IPv4 address", text: $address)
                    addressField("Subnet mask", text: $subnetMask)
                    addressField("Gateway (optional)", text: $gateway)
                }
                if addressing == nil {
                    Text("Enter a usable IPv4 address and subnet mask. The gateway must be on the same subnet.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            SecureField("Administrator password", text: $password)
                .textContentType(.password)
        }
        .disabled(busy != nil)
    }

    private func detail(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled)
        }
    }

    private func addressField(_ label: String, text: Binding<String>) -> some View {
        GridRow {
            Text(label)
            TextField(label, text: text).labelsHidden()
        }
    }

    private func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func apply(_ change: SADPSetup.Change) {
        guard busy == nil, pending == nil, let current else { return }
        let submittedPassword = password
        switch change {
        case .activate: busy = "Activating camera and checking its status…"
        case .network: busy = "Applying network settings and finding the camera…"
        }
        Task {
            defer { busy = nil }
            do {
                let outcome = try await SADPSetup.apply(change, to: current.device, password: submittedPassword)
                if let found = outcome.device { state.updateDiscovery(found) }
                if outcome.verified, let found = outcome.device {
                    complete(change, device: found)
                } else {
                    pending = change
                    hasError = true
                    feedback = outcome.acknowledged
                        ? "The camera accepted the request. Click Check Status to verify the change."
                        : "The camera’s response was inconclusive. Click Check Status before sending another request."
                }
            } catch {
                hasError = true
                feedback = error.localizedDescription
            }
        }
    }

    private func checkStatus() {
        guard busy == nil else { return }
        busy = "Checking the camera’s LAN status…"
        Task {
            await state.discover()
            busy = nil
            guard let current else {
                hasError = true
                feedback = "The selected device did not reply. Check its connection and try Check Status again."
                return
            }
            if let pending, pending.matches(current.device) {
                complete(pending, device: current)
            } else {
                hasError = false
                feedback = current.hasLocalAddress && current.device.activation == .active
                    ? "The camera is reachable. Choose Add… from the Devices list to connect it."
                    : "The device’s reported settings are shown above."
                pending = nil
            }
        }
    }

    private func complete(_ change: SADPSetup.Change, device: DiscoveredHikvisionDevice) {
        pending = nil
        hasError = false
        confirmation = ""
        switch change {
        case .activate:
            feedback = "The camera is active. Choose DHCP or set a static IPv4 address."
        case .network(let addressing):
            password = ""
            if device.hasLocalAddress {
                feedback = "Network settings verified. Choose Add… from the Devices list to connect the camera."
            } else if addressing == .dhcp {
                feedback = "DHCP is enabled. Click Check Status to look for the camera’s new LAN address."
            } else {
                feedback = "Network settings verified. The camera’s address is outside this Mac’s local subnet."
            }
        }
    }
}
