import SwiftUI
import UIKit

/// What Find TV has to say right now.
enum FindTVPhase: Equatable {
    case searching
    case found
    case empty
    case unsupported
    case denied

    static func resolve(
        isSearching: Bool,
        hasDevices: Bool,
        networkLikelyDenied: Bool,
        sawOtherDevices: Bool
    ) -> FindTVPhase {
        if hasDevices { return .found }
        if isSearching { return .searching }
        if networkLikelyDenied { return .denied }
        return sawOtherDevices ? .unsupported : .empty
    }

    var title: String {
        switch self {
        case .searching: return "Find Your TV"
        case .found: return "Choose Your TV"
        case .empty: return "No TVs Found"
        case .unsupported: return "No Supported TV"
        case .denied: return "Turn On Local Network"
        }
    }

    var message: String {
        switch self {
        case .searching: return "Turn it on and join the same Wi-Fi."
        case .found: return "Tap the one you want to control."
        case .empty: return "Check these, then scan again."
        case .unsupported: return "Orbit saw devices on your Wi-Fi, but none it can control."
        case .denied: return "It may be off, so Orbit can’t see your TV."
        }
    }
}

struct DiscoveryView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppSettings.Keys.tvSetupDeferred) private var tvSetupDeferred = true

    private let showsCloseButton: Bool
    private let savedRowID = "saved-tv-row"

    @State private var showManualAddress = false
    @State private var showPro = false
    @State private var showStillLooking = false
    /// The row being connected: a device ID, or `savedRowID`.
    @State private var connectingID: String?
    @State private var connectTask: Task<Void, Never>?
    @State private var reconnectError: String?
    /// A Beta TV waiting for the user to read what that means.
    @State private var betaDevice: TVDevice?

    init(showsCloseButton: Bool = false) {
        self.showsCloseButton = showsCloseButton
    }

    private var discovery: DiscoveryService { appModel.discovery }

    private var phase: FindTVPhase {
        .resolve(
            isSearching: discovery.isSearching,
            hasDevices: !discovery.devices.isEmpty,
            networkLikelyDenied:
                discovery.localNetworkDenied ||
                appModel.localNetworkAccessLikelyDenied,
            sawOtherDevices: discovery.sawNetworkResponders
        )
    }

    var body: some View {
        NavigationStack {
            OrbitScreen {
                OrbitHero(
                    title: phase.title,
                    message: phase.message,
                    systemImage: phase == .denied ? "wifi" : "tv"
                )

                content
            } footer: {
                actions
            }
            .animation(OrbitMotion.fade, value: phase)
            .animation(OrbitMotion.fade, value: connectingID)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if appModel.currentDevice == nil {
                    OrbitBarItem(placement: .topBarTrailing) {
                        cancelConnecting()
                        tvSetupDeferred = true
                        dismiss()
                    } label: {
                        Text("Later")
                            .padding(.horizontal, 18)
                    }
                } else if showsCloseButton {
                    OrbitBarItem(placement: .topBarLeading) {
                        cancelConnecting()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .accessibilityLabel("Close")
                    }
                }
            }
            .navigationDestination(item: $betaDevice) { device in
                BetaTVView(platform: device.platform) {
                    betaDevice = nil
                    connect(to: device)
                } onCancel: {
                    betaDevice = nil
                }
            }
            .navigationDestination(isPresented: $showManualAddress) {
                TVAddressView(
                    onConnected: { dismiss() },
                    onNeedsPro: {
                        showManualAddress = false
                        showPro = true
                    }
                )
            }
        }
        .tint(.primary)
        .task {
            discovery.startScan()
        }
        .task(id: discovery.isSearching) {
            showStillLooking = false

            guard discovery.isSearching else { return }

            try? await Task.sleep(for: .seconds(2))

            guard !Task.isCancelled, discovery.isSearching else { return }

            showStillLooking = true
        }
        .onChange(of: phase) { _, newPhase in
            UIAccessibility.post(
                notification: .announcement,
                argument: "\(newPhase.title). \(newPhase.message)"
            )
        }
        .onChange(of: showManualAddress) { _, isShown in
            if isShown {
                // The address check and the scan share their state.
                discovery.stopScan()
            } else if discovery.devices.isEmpty {
                discovery.startScan()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background { stopWork() }

            guard newPhase == .active,
                  !showManualAddress,
                  discovery.devices.isEmpty,
                  !discovery.isSearching else {
                return
            }

            discovery.startScan()
        }
        .onChange(of: appModel.currentDevice?.id) { oldValue, newValue in
            guard showsCloseButton,
                  oldValue != newValue,
                  newValue != nil else {
                return
            }

            dismiss()
        }
        .onDisappear(perform: stopWork)
        .sheet(isPresented: $showPro) {
            PremiumView()
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .searching:
            VStack(spacing: 8) {
                savedTVRow

                if connectingID == nil {
                    OrbitStatus(text: searchStatus)
                }
            }

        case .found:
            VStack(spacing: 8) {
                savedTVRow

                ForEach(otherDevices) { device in
                    deviceRow(device)
                }

                if connectingID == nil {
                    if discovery.isSearching {
                        OrbitStatus(text: searchStatus)
                    } else {
                        Button("Scan Again") { scanAgain() }
                            .buttonStyle(
                                OrbitSecondaryButtonStyle(height: 44, fillsWidth: false)
                            )
                            .padding(.top, 8)
                    }
                }
            }

        case .empty:
            VStack(spacing: 16) {
                savedTVRow

                OrbitFactList {
                    OrbitFact(
                        symbol: .icon("power"),
                        title: "The TV is on",
                        detail: "Standby may not be enough"
                    )
                    OrbitFact(
                        symbol: .icon("wifi"),
                        title: "Same Wi-Fi as this iPhone",
                        detail: "Not a guest network"
                    )
                    OrbitFact(
                        symbol: .icon("tv"),
                        title: "A supported TV",
                        detail: "Samsung, LG, Google TV or Android TV"
                    )
                }
            }

        case .unsupported:
            VStack(spacing: 16) {
                savedTVRow

                OrbitFactList {
                    OrbitFact(
                        symbol: .icon("checkmark"),
                        title: "Works with",
                        detail: "Samsung, LG, Google TV and Android TV"
                    )
                    OrbitFact(
                        symbol: .icon("info.circle"),
                        title: "In Beta",
                        detail: "Vizio, older Philips and Panasonic, and Vestel-made TVs such as Daewoo"
                    )
                    OrbitFact(
                        symbol: .icon("xmark"),
                        title: "Not yet",
                        detail: "Roku, Fire TV and Hisense VIDAA"
                    )
                }
            }

        case .denied:
            OrbitFactList {
                OrbitFact(
                    symbol: .number(1),
                    title: "Open iPhone Settings",
                    detail: "Use the button below"
                )
                OrbitFact(
                    symbol: .number(2),
                    title: "Turn on Local Network",
                    detail: "The switch is on Orbit’s page"
                )
                OrbitFact(
                    symbol: .number(3),
                    title: "Come back here",
                    detail: "Orbit scans again by itself"
                )
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        if connectingID != nil {
            Button("Cancel") { cancelConnecting() }
                .buttonStyle(OrbitSecondaryButtonStyle())
        } else {
            switch phase {
            case .searching, .found:
                enterAddressButton
                    .buttonStyle(OrbitSecondaryButtonStyle())

            case .empty:
                Button("Scan Again") { scanAgain() }
                    .buttonStyle(OrbitPrimaryButtonStyle())
                enterAddressButton
                    .buttonStyle(OrbitSecondaryButtonStyle())

            case .unsupported:
                enterAddressButton
                    .buttonStyle(OrbitPrimaryButtonStyle())
                Button("Scan Again") { scanAgain() }
                    .buttonStyle(OrbitSecondaryButtonStyle())

            case .denied:
                Button("Open iPhone Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(OrbitPrimaryButtonStyle())
                Button("Scan Again") { scanAgain() }
                    .buttonStyle(OrbitSecondaryButtonStyle())
            }
        }
    }

    private var enterAddressButton: some View {
        Button("Enter IP Address") {
            showManualAddress = true
        }
    }

    private var searchStatus: String {
        if showStillLooking { return "Still looking…" }
        return discovery.lastReachedRecord == nil && discovery.devices.isEmpty
            ? "Looking for TVs…"
            : "Looking for other TVs…"
    }

    // MARK: Rows

    /// One tap back into the TV used last, without waiting for the scan.
    /// Black only while no other black button is on screen.
    @ViewBuilder
    private var savedTVRow: some View {
        if let record = discovery.lastReachedRecord {
            let isConnecting = connectingID == savedRowID

            VStack(spacing: 8) {
                Button {
                    reconnect(record)
                } label: {
                    OrbitTVRow(
                        title: isConnecting
                            ? record.name
                            : "Reconnect to \(record.name)",
                        subtitle: isConnecting
                            ? "Connecting…"
                            : savedSubtitle(record),
                        accessory: isConnecting ? .spinner : .reconnect,
                        isProminent: isConnecting ||
                            phase == .searching ||
                            phase == .found
                    )
                }
                .buttonStyle(OrbitPressStyle(cornerRadius: 34))
                .modifier(ConnectingRow(id: savedRowID, connectingID: connectingID))

                if let reconnectError {
                    OrbitErrorText(reconnectError)
                        .padding(.vertical, 4)
                }
            }
        }
    }

    private func deviceRow(_ device: TVDevice) -> some View {
        let isConnecting = connectingID == device.id

        return Button {
            choose(device)
        } label: {
            OrbitTVRow(
                title: device.name,
                subtitle: isConnecting
                    ? "Connecting…"
                    : device.platform.displayName,
                accessory: isConnecting ? .spinner : .chevron,
                isProminent: isConnecting,
                tag: device.platform.isBeta ? "Beta" : nil
            )
        }
        .buttonStyle(OrbitPressStyle(cornerRadius: 34))
        .modifier(ConnectingRow(id: device.id, connectingID: connectingID))
    }

    /// The saved TV has its own row, so the list leaves it out.
    private var otherDevices: [TVDevice] {
        discovery.devices.filter { !isSavedTV($0) }
    }

    private func isSavedTV(_ device: TVDevice) -> Bool {
        guard let record = discovery.lastReachedRecord else { return false }

        return record.platformRawValue == device.platform.rawValue &&
            record.host.lowercased() == device.host.lowercased()
    }

    private func savedSubtitle(_ record: LastReachedTVRecord) -> String {
        guard let date = record.lastConnectedAt else { return record.host }
        return "Last used " + LastReachedTVStore.relativeCaption(for: date)
    }

    // MARK: Actions

    private func scanAgain() {
        Haptics.shared.play(.key)
        reconnectError = nil
        discovery.startScan()
    }

    private func choose(_ device: TVDevice) {
        guard connectingID == nil else { return }

        Haptics.shared.play(.key)
        reconnectError = nil
        // The TV is chosen. Later results must not change its row.
        discovery.stopScan()

        if appModel.needsBetaNotice(device) {
            betaDevice = device
        } else {
            connect(to: device)
        }
    }

    private func connect(to device: TVDevice) {
        connectingID = device.id
        connectTask = Task { await finishSelecting(device) }
    }

    private func reconnect(_ record: LastReachedTVRecord) {
        guard connectingID == nil else { return }

        Haptics.shared.play(.key)
        reconnectError = nil

        // The scan's own result carries the TV's real name and identity.
        let scanned = discovery.devices.first(where: isSavedTV)

        guard let device = scanned ?? LastReachedTVStore.makeDevice(from: record) else {
            showReconnectError("This saved TV isn’t supported in this version of Orbit.")
            return
        }

        connectingID = savedRowID
        connectTask = Task {
            // Reach the TV first: if none of its own remote ports answer,
            // the connection cannot succeed, so name the likely cause.
            if scanned == nil {
                let isReachable = await LastReachedTVStore.isReachable(record)

                guard !Task.isCancelled else { return }

                guard isReachable else {
                    connectingID = nil
                    showReconnectError(
                        "Orbit couldn’t reach this TV at \(record.host). It may be off or on a different Wi-Fi."
                    )
                    return
                }
            }

            await finishSelecting(device)
        }
    }

    private func finishSelecting(_ device: TVDevice) async {
        let accepted = await appModel.prepareSelection(device)

        guard !Task.isCancelled else { return }

        connectingID = nil

        if accepted {
            dismiss()
        } else if appModel.pendingProCandidateName != nil {
            showPro = true
        }
    }

    private func showReconnectError(_ message: String) {
        reconnectError = message
        Haptics.shared.play(.failure)
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    private func stopWork() {
        cancelConnecting()
        discovery.stopScan()
    }

    private func cancelConnecting() {
        connectTask?.cancel()
        connectTask = nil
        connectingID = nil
    }
}

/// While one row connects, the others step back and stop responding.
private struct ConnectingRow: ViewModifier {
    let id: String
    let connectingID: String?

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(connectingID == nil)
            .disabled(connectingID != nil && connectingID != id)
            .opacity(connectingID == nil || connectingID == id ? 1 : 0.4)
    }
}

// MARK: - Enter TV address

private struct TVAddressView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.scenePhase) private var scenePhase

    let onConnected: () -> Void
    let onNeedsPro: () -> Void

    @State private var address = ""
    @State private var isConnecting = false
    @State private var failedAddress: String?
    @State private var connectTask: Task<Void, Never>?
    @State private var betaDevice: TVDevice?
    @FocusState private var isFocused: Bool

    private var trimmedAddress: String {
        address.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Editing the address clears the error until the next try.
    private var error: String? {
        guard !isConnecting, failedAddress == trimmedAddress else { return nil }
        return appModel.discovery.lastError
    }

    var body: some View {
        OrbitScreen {
            OrbitHero(
                title: "Enter TV Address",
                message: "It’s in your TV’s network settings.",
                systemImage: nil
            )

            VStack(spacing: 12) {
                TextField(
                    "TV address",
                    text: $address,
                    prompt: Text(verbatim: "192.168.1.24")
                        .foregroundStyle(Color.orbitSecondary.opacity(0.8))
                )
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
                .keyboardType(.numbersAndPunctuation)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit(connect)
                .focused($isFocused)
                .accessibilityLabel("TV address")
                .disabled(isConnecting)
                .padding(.horizontal, 20)
                .frame(minHeight: 68)
                .background(
                    Capsule()
                        .fill(error == nil ? Color.orbitSurface : .orbitErrorSurface)
                )
                .contentShape(Capsule())
                .onTapGesture { isFocused = true }

                if let error {
                    OrbitErrorText(error)
                }

                Button(action: connect) {
                    if isConnecting {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Connecting…")
                        }
                    } else {
                        Text(error == nil ? "Connect" : "Try Again")
                    }
                }
                .buttonStyle(OrbitPrimaryButtonStyle())
                .disabled(isConnecting || trimmedAddress.isEmpty)
            }

            if error == nil {
                TVAddressPaths()
            } else {
                VStack(spacing: 8) {
                    if appModel.discovery.localNetworkDenied {
                        Button("Open iPhone Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    }

                    NavigationLink {
                        OrbitScreen {
                            OrbitHero(
                                title: "Find the Address",
                                message: "Menu names can vary by TV model.",
                                systemImage: nil
                            )
                            TVAddressPaths()
                        } footer: {}
                    } label: {
                        linkLabel("Where to find the address")
                    }

                    if appModel.discovery.lastDiagnostics != nil {
                        NavigationLink {
                            TVDiagnosticsView()
                        } label: {
                            linkLabel("What Orbit checked")
                        }
                    }
                }
                .buttonStyle(OrbitSecondaryButtonStyle())
            }
        } footer: {}
        .scrollDismissesKeyboard(.interactively)
        .animation(OrbitMotion.fade, value: error)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $betaDevice) { device in
            BetaTVView(platform: device.platform) {
                betaDevice = nil
                isConnecting = true
                connectTask = Task { await finishSelecting(device) }
            } onCancel: {
                betaDevice = nil
            }
        }
        // Also runs when a help page is pushed, when nothing is running.
        .onDisappear(perform: cancel)
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { cancel() }
        }
    }

    private func cancel() {
        connectTask?.cancel()
        isConnecting = false
    }

    private func linkLabel(_ title: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.bold))
                .foregroundStyle(Color.orbitSecondary)
        }
    }

    private func connect() {
        guard !isConnecting, !trimmedAddress.isEmpty else { return }

        let host = trimmedAddress
        isFocused = false
        isConnecting = true
        failedAddress = nil
        Haptics.shared.play(.key)

        connectTask = Task {
            let device = await appModel.discovery.addManualTV(host: host)

            guard !Task.isCancelled else { return }

            guard let device else {
                isConnecting = false
                failedAddress = host
                Haptics.shared.play(.failure)
                if let message = appModel.discovery.lastError {
                    UIAccessibility.post(notification: .announcement, argument: message)
                }
                return
            }

            if appModel.needsBetaNotice(device) {
                isConnecting = false
                betaDevice = device
            } else {
                await finishSelecting(device)
            }
        }
    }

    private func finishSelecting(_ device: TVDevice) async {
        let accepted = await appModel.prepareSelection(device)

        guard !Task.isCancelled else { return }

        isConnecting = false

        if accepted {
            onConnected()
        } else if appModel.pendingProCandidateName != nil {
            onNeedsPro()
        }
    }
}

/// Shown once, before the first connection to a brand Orbit is still learning.
private struct BetaTVView: View {
    let platform: TVPlatform
    let onConnect: () -> Void
    let onCancel: () -> Void

    var body: some View {
        OrbitScreen {
            OrbitHero(
                title: "\(platform.brandName) Is in Beta",
                message: "Support for these TVs is new, so some buttons may not work."
            )

            OrbitFactList {
                OrbitFact(
                    symbol: .icon("appletvremote.gen4"),
                    title: "Try it before you buy Pro",
                    detail: "The basic buttons are free"
                )
                OrbitFact(
                    symbol: .icon("exclamationmark.circle"),
                    title: "Something not working?",
                    detail: "Tell us in Settings, under Help"
                )
            }
        } footer: {
            Button("Connect", action: onConnect)
                .buttonStyle(OrbitPrimaryButtonStyle())
            Button("Choose Another TV", action: onCancel)
                .buttonStyle(OrbitSecondaryButtonStyle())
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct TVAddressPaths: View {
    private let paths = [
        ("Samsung", "Settings › Connection or General › Network › Network Status › IP Settings"),
        ("LG", "Settings › Network › Wi-Fi Connection › your network"),
        ("Google TV", "Settings › Network & Internet › your network")
    ]

    var body: some View {
        VStack(spacing: 16) {
            ForEach(paths, id: \.0) { brand, path in
                VStack(alignment: .leading, spacing: 2) {
                    Text(brand)
                        .font(.subheadline.weight(.semibold))
                    Text(path)
                        .font(.footnote)
                        .foregroundStyle(Color.orbitSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 8)
    }
}

private struct TVDiagnosticsView: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        OrbitScreen {
            if let report = appModel.discovery.lastDiagnostics {
                OrbitHero(
                    title: "What Orbit Checked",
                    message: "Each TV brand answers in its own way. No answer usually means it isn’t that brand.",
                    systemImage: nil
                )

                OrbitFactList {
                    ForEach(rows(report)) { row in
                        OrbitFact(
                            symbol: .icon(row.answered ? "checkmark" : "xmark"),
                            title: row.title,
                            detail: "\(row.note) (\(row.portsLabel))"
                        )
                        .accessibilityValue(row.answered ? "Answered" : row.closed ? "Closed" : "No answer")
                    }

                    if report.legacyAndroidTVServices > 0 {
                        OrbitFact(
                            symbol: .icon("checkmark"),
                            title: "Older Android TV protocol",
                            detail: "Found on your network: an older Android TV box. This version can’t pair with it."
                        )
                    }
                }

                if let detail = report.detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(Color.orbitSecondary)
                        .multilineTextAlignment(.center)
                }
            }
        } footer: {
            Button {
                Haptics.shared.play(.key)
                Task { await appModel.discovery.retryDiagnostics() }
            } label: {
                if appModel.discovery.isSearching {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Checking…")
                    }
                } else {
                    Text("Check Again")
                }
            }
            .buttonStyle(OrbitSecondaryButtonStyle())
            .disabled(appModel.discovery.isSearching)
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    // One row per probed protocol family, with the sleep hint applied
    // when the wake port stayed silent but the remote service answered.
    private func rows(_ report: TVDiagnosticsReport) -> [DiagnosticsRowModel] {
        let remoteServiceAnswered = report.openFindings.contains {
            $0.kind == .androidTVRemote || $0.kind == .androidTVPairing
        }

        return TVNetworkDiagnostics.serviceRows.map { row in
            let answered = report.openFindings.contains { $0.kind == row.kind }
            let closed = !answered && row.ports.contains(where: report.closedPorts.contains)
            let ports = row.ports.map(String.init).joined(separator: ", ")

            return DiagnosticsRowModel(
                id: row.kind,
                title: row.kind.meaning,
                portsLabel: row.ports.count == 1 ? "port \(ports)" : "ports \(ports)",
                answered: answered,
                closed: closed,
                note: TVNetworkDiagnostics.note(
                    for: row.kind,
                    answered: answered,
                    closed: closed,
                    remoteServiceAnswered: remoteServiceAnswered
                )
            )
        }
    }
}

private struct DiagnosticsRowModel: Identifiable {
    let id: TVServiceKind
    let title: String
    let portsLabel: String
    let answered: Bool
    let closed: Bool
    let note: String
}

// MARK: - Your TVs

/// The saved TVs. Tapping one switches to it; the info button opens
/// its details, like the Wi-Fi list in iPhone Settings.
struct DevicesView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    @State private var path: [String] = []
    @State private var showAddTV = false
    @State private var showPremium = false
    /// The TV in use when another sheet opened over this one.
    @State private var previousID: String?
    /// The TVs that answered just now.
    @State private var readyIDs: Set<String> = []

    private var current: TVDevice? { appModel.currentDevice }
    private var others: [TVDevice] { appModel.otherSavedTVs }
    private var canReconnect: Bool { appModel.connectionState == .unavailable }

    var body: some View {
        NavigationStack(path: $path) {
            OrbitScreen(spacing: 24) {
                VStack(alignment: .leading, spacing: 0) {
                    if let current {
                        currentGroup(current)
                    }

                    if !others.isEmpty {
                        OrbitGroupTitle("Switch to")
                        othersGroup
                    }

                    if !appModel.purchases.isPremium {
                        Text(
                            others.isEmpty
                                ? "One TV on Free. Add more with Orbit Pro."
                                : "Orbit Free controls one TV. Your other TVs stay saved here."
                        )
                        .font(.footnote)
                        .foregroundStyle(Color.orbitSecondary)
                        .padding(.horizontal, 14)
                        .padding(.top, 10)
                    }
                }
                .padding(.top, OrbitLayout.listTop)
            } footer: {
                addButton
            }
            .animation(OrbitMotion.fade, value: appModel.connectionState)
            .animation(OrbitMotion.fade, value: readyIDs)
            .navigationTitle("Your TVs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                OrbitBarItem(placement: .topBarLeading) {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .accessibilityLabel("Close")
                }
            }
            .navigationDestination(for: String.self) { deviceID in
                TVDetailsView(
                    deviceID: deviceID,
                    isReady: readyIDs.contains(deviceID),
                    onSwitch: switchTo,
                    onNeedsPro: openPremium
                )
            }
        }
        .tint(.primary)
        .sheet(isPresented: $showAddTV, onDismiss: closeIfSwitched) {
            // Free users come here too: their one TV may have a new
            // address. The one-TV rule applies when a TV is chosen.
            DiscoveryView(showsCloseButton: true)
        }
        .sheet(isPresented: $showPremium, onDismiss: closeIfSwitched) {
            PremiumView()
        }
        .task(id: others.map(\.id)) {
            await checkOthers()
        }
    }

    private func currentGroup(_ device: TVDevice) -> some View {
        let isConnected = appModel.connectionState == .connected

        return OrbitGroup {
            SavedTVRow(
                name: device.name,
                status: appModel.connectionState.label,
                tone: isConnected ? .ready : canReconnect ? .error : .plain,
                accessory: isConnected ? .checkmark : nil,
                onSelect: { dismiss() },
                onDetails: { path = [device.id] }
            )

            if canReconnect {
                Button("Reconnect") {
                    Haptics.shared.play(.key)
                    appModel.connectFromUserAction()
                }
                .buttonStyle(OrbitPrimaryButtonStyle(height: 48))
                .padding([.horizontal, .bottom], 16)
                .accessibilityLabel(appModel.reconnectButtonTitle)
            }
        }
    }

    private var othersGroup: some View {
        OrbitGroup {
            ForEach(others) { device in
                if device.id != others.first?.id {
                    OrbitRowDivider(leading: 66)
                }

                let isLocked = !appModel.canChoose(device)
                let isReady = readyIDs.contains(device.id) && !isLocked

                SavedTVRow(
                    name: device.name,
                    status: status(for: device, isReady: isReady, isLocked: isLocked),
                    tone: isReady ? .ready : .plain,
                    accessory: isLocked ? .pro : nil,
                    onSelect: { switchTo(device) },
                    onDetails: { path = [device.id] }
                )
            }
        }
    }

    /// Black, unless Reconnect is already this screen's main action.
    @ViewBuilder
    private var addButton: some View {
        let button = Button("Add a TV") {
            previousID = current?.id
            showAddTV = true
        }

        if canReconnect {
            button.buttonStyle(OrbitSecondaryButtonStyle())
        } else {
            button.buttonStyle(OrbitPrimaryButtonStyle())
        }
    }

    private func status(
        for device: TVDevice,
        isReady: Bool,
        isLocked: Bool
    ) -> String {
        let place = device.roomName ?? device.platform.brandName

        if isLocked { return place }
        if isReady { return "\(place) · Ready" }

        guard let date = appModel.lastConnectedDate(for: device.id) else {
            return place
        }

        return "\(place) · Used \(LastReachedTVStore.relativeCaption(for: date))"
    }

    private func switchTo(_ device: TVDevice) {
        if appModel.activate(device) {
            Haptics.shared.play(.selection)
            dismiss()
        } else {
            openPremium()
        }
    }

    private func openPremium() {
        previousID = current?.id
        showPremium = true
    }

    /// Adding a TV or buying Pro for one already switched to it.
    private func closeIfSwitched() {
        if current?.id != previousID {
            dismiss()
        }
    }

    private func checkOthers() async {
        let devices = others

        await withTaskGroup(of: (String, Bool).self) { group in
            for device in devices {
                group.addTask {
                    let isReady = await LastReachedTVStore.isReachable(
                        platform: device.platform,
                        host: device.host,
                        fallbackPort: device.port
                    )
                    return (device.id, isReady)
                }
            }

            for await (deviceID, isReady) in group where !Task.isCancelled {
                if isReady {
                    readyIDs.insert(deviceID)
                } else {
                    readyIDs.remove(deviceID)
                }
            }
        }
    }
}

/// How a TV is doing, with a green dot when it answers.
private struct TVStatusText: View {
    enum Tone {
        case plain, ready, error
    }

    let text: String
    let tone: Tone
    var font: Font = .footnote

    var body: some View {
        HStack(spacing: 6) {
            if tone == .ready {
                Circle()
                    .fill(Color.orbitConnected)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
            }

            Text(text)
                .font(font)
                .foregroundStyle(tone == .error ? Color.orbitError : .orbitSecondary)
        }
    }
}

private struct SavedTVRow: View {
    enum Accessory {
        case checkmark, pro
    }

    let name: String
    let status: String
    let tone: TVStatusText.Tone
    let accessory: Accessory?
    let onSelect: () -> Void
    let onDetails: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onSelect) {
                HStack(spacing: 12) {
                    if !dynamicTypeSize.isAccessibilitySize {
                        OrbitBadge(symbol: .icon("tv"), fill: .orbitBadge)
                    }

                    VStack(alignment: .leading, spacing: 1) {
                        Text(name)
                            .font(.headline)
                        TVStatusText(text: status, tone: tone)
                    }
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    switch accessory {
                    case .checkmark:
                        Image(systemName: "checkmark")
                            .font(.body.weight(.semibold))
                            .accessibilityHidden(true)
                    case .pro:
                        OrbitProTag()
                    case nil:
                        EmptyView()
                    }
                }
                .foregroundStyle(.primary)
                .padding(.leading, 14)
                .padding(.vertical, 10)
                .frame(minHeight: 68)
                .contentShape(Rectangle())
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(accessory == .checkmark ? .isSelected : [])

            Button(action: onDetails) {
                Image(systemName: "info.circle")
                    .font(.system(size: 21))
                    .foregroundStyle(.primary)
                    .frame(width: 52)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Details for \(name)")
        }
        .buttonStyle(OrbitRowButtonStyle())
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - TV Details

private struct TVDetailsView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    @State var deviceID: String
    let isReady: Bool
    let onSwitch: (TVDevice) -> Void
    let onNeedsPro: () -> Void

    @State private var showRoom = false
    @State private var showWakeAddress = false
    @State private var showRename = false
    @State private var newName = ""
    @State private var showForget = false
    @State private var isForgotten = false

    /// Gone right after Forget, while this page slides away.
    private var device: TVDevice? {
        appModel.deviceStore.devices.first { $0.id == deviceID }
    }

    private var isCurrent: Bool { appModel.currentDevice?.id == deviceID }

    private var trimmedName: String {
        newName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        OrbitScreen(spacing: OrbitLayout.groupGap) {
            if let device {
                summary(device)
                    .padding(.top, OrbitLayout.listTop)
                labels(device)
                facts(device)
            }
        } footer: {
            Button("Forget This TV") {
                showForget = true
            }
            .buttonStyle(OrbitSecondaryButtonStyle(ink: .orbitError))
            .disabled(device == nil)
        }
        .navigationTitle("TV Details")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: appModel.currentDevice?.id) { oldID, newID in
            // A TV can get its permanent ID when it answers. Follow it.
            if !isForgotten, oldID == deviceID, device == nil, let newID {
                deviceID = newID
            }
        }
        .navigationDestination(isPresented: $showRoom) {
            TVRoomView(deviceID: deviceID, room: device?.roomName ?? "")
        }
        .navigationDestination(isPresented: $showWakeAddress) {
            TVWakeAddressView(
                deviceID: deviceID,
                address: device?.manualWakeMAC ?? ""
            )
        }
        .alert("Rename TV", isPresented: $showRename) {
            TextField("TV name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                if let device, !trimmedName.isEmpty {
                    appModel.deviceStore.rename(device, to: trimmedName)
                }
            }
            .disabled(trimmedName.isEmpty)
        } message: {
            Text("Only changes the name in Orbit.")
        }
        .alert("Forget \(device?.name ?? "this TV")?", isPresented: $showForget) {
            Button("Cancel", role: .cancel) {}
            Button("Forget", role: .destructive) {
                guard let device else { return }

                isForgotten = true
                dismiss()
                appModel.forget(device)
            }
        } message: {
            Text("Orbit removes its name, room and favorite apps. You can add this TV again, but may need to pair it again.")
        }
    }

    private func summary(_ device: TVDevice) -> some View {
        OrbitGroup {
            HStack(spacing: 14) {
                OrbitBadge(symbol: .icon("tv"), size: 48, fill: .orbitBadge)

                VStack(alignment: .leading, spacing: 1) {
                    Text(device.name)
                        .font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    status
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(OrbitLayout.cardPadding)

            if !isCurrent {
                Button("Connect") {
                    onSwitch(device)
                }
                .buttonStyle(OrbitPrimaryButtonStyle(height: 48))
                .padding([.horizontal, .bottom], OrbitLayout.cardPadding)
            } else if appModel.connectionState == .unavailable {
                Button("Reconnect") {
                    Haptics.shared.play(.key)
                    appModel.connectFromUserAction()
                }
                .buttonStyle(OrbitPrimaryButtonStyle(height: 48))
                .padding([.horizontal, .bottom], OrbitLayout.cardPadding)
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        if isCurrent {
            let state = appModel.connectionState
            TVStatusText(
                text: state.label,
                tone: state == .connected ? .ready : state == .unavailable ? .error : .plain,
                font: .subheadline
            )
        } else {
            TVStatusText(
                text: isReady ? "Ready" : "Not answering right now",
                tone: isReady ? .ready : .plain,
                font: .subheadline
            )
        }
    }

    private func labels(_ device: TVDevice) -> some View {
        let isPremium = appModel.purchases.isPremium

        return OrbitGroup {
            Button {
                newName = device.name
                showRename = true
            } label: {
                OrbitValueRow(title: "Name", value: device.name, isButton: true)
            }

            OrbitRowDivider(leading: 18)

            Button {
                if isPremium {
                    showRoom = true
                } else {
                    onNeedsPro()
                }
            } label: {
                OrbitValueRow(
                    title: "Room",
                    value: isPremium ? device.roomName ?? "None" : nil,
                    isButton: true
                )
            }
        }
        .buttonStyle(OrbitRowButtonStyle())
    }

    private func facts(_ device: TVDevice) -> some View {
        OrbitGroup {
            OrbitValueRow(title: "Brand", value: device.platform.brandName)
            OrbitRowDivider(leading: 18)
            OrbitValueRow(title: "Address", value: device.host)

            if let lastUsed {
                OrbitRowDivider(leading: 18)
                OrbitValueRow(title: "Last used", value: lastUsed)
            }

            if canWake(device) {
                OrbitRowDivider(leading: 18)

                Button {
                    showWakeAddress = true
                } label: {
                    OrbitValueRow(
                        title: "Wake address",
                        value: device.manualWakeMAC ??
                            (device.wakeAddresses.isEmpty ? "None" : "Automatic"),
                        isButton: true
                    )
                }
                .buttonStyle(OrbitRowButtonStyle())
            }
        }
    }

    /// Only a TV Orbit knows for certain may be woken.
    private func canWake(_ device: TVDevice) -> Bool {
        device.platform != .panasonic && appModel.hasConnectedBefore(device.id) &&
            TVReconnectIdentity.expectedID(for: device) == device.id
    }

    private var lastUsed: String? {
        if isCurrent, appModel.connectionState == .connected { return "Now" }

        guard let date = appModel.lastConnectedDate(for: deviceID) else { return nil }

        let caption = LastReachedTVStore.relativeCaption(for: date)
        return caption.prefix(1).uppercased() + caption.dropFirst()
    }
}

private struct TVRoomView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    let deviceID: String
    @State var room: String

    private let suggestions = ["Living Room", "Bedroom", "Kitchen", "Office"]

    private var trimmed: String {
        room.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        OrbitScreen(spacing: 24) {
            VStack(alignment: .leading, spacing: 0) {
                TextField("Room name", text: $room)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
                    .onSubmit(save)
                    .padding(.horizontal, 22)
                    .frame(minHeight: OrbitLayout.keyHeight)
                    .background(Capsule().fill(Color.orbitSurface))

                Text("Shown under the TV’s name. It stays on this iPhone.")
                    .font(.footnote)
                    .foregroundStyle(Color.orbitSecondary)
                    .padding(.horizontal, 14)
                    .padding(.top, 10)

                OrbitGroupTitle("Or pick one")

                OrbitGroup {
                    ForEach(suggestions, id: \.self) { suggestion in
                        choice(suggestion, value: suggestion)
                        OrbitRowDivider(leading: 18)
                    }
                    choice("No Room", value: "")
                }
                .buttonStyle(OrbitRowButtonStyle())
            }
            .padding(.top, OrbitLayout.listTop)
        } footer: {
            Button("Save", action: save)
                .buttonStyle(OrbitPrimaryButtonStyle())
        }
        .navigationTitle("Room")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func choice(_ title: String, value: String) -> some View {
        let isChosen = trimmed == value

        return Button {
            Haptics.shared.play(.selection)
            room = value
        } label: {
            HStack {
                Text(title)
                    .font(.body.weight(.medium))
                    .frame(maxWidth: .infinity, alignment: .leading)

                if isChosen {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .frame(minHeight: OrbitLayout.rowHeight)
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private func save() {
        appModel.deviceStore.setRoomName(for: deviceID, to: trimmed)
        dismiss()
    }
}

/// The network hardware address Reconnect uses to turn on a sleeping TV.
private struct TVWakeAddressView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    let deviceID: String
    @State var address: String

    private var isValid: Bool {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || TVMACAddress.bytes(trimmed) != nil
    }

    var body: some View {
        OrbitScreen(spacing: 24) {
            VStack(alignment: .leading, spacing: 0) {
                TextField(
                    "Wake address",
                    text: $address,
                    prompt: Text(verbatim: "00:11:22:33:44:55")
                        .foregroundStyle(Color.orbitSecondary.opacity(0.8))
                )
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit(save)
                .padding(.horizontal, 22)
                .frame(minHeight: OrbitLayout.keyHeight)
                .background(Capsule().fill(Color.orbitSurface))

                Text("Lets Reconnect try to turn on a sleeping TV. Enter the Ethernet MAC address from the TV’s network settings, or leave it empty. Not every TV allows this.")
                    .font(.footnote)
                    .foregroundStyle(Color.orbitSecondary)
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
            }
            .padding(.top, OrbitLayout.listTop)
        } footer: {
            Button("Save", action: save)
                .buttonStyle(OrbitPrimaryButtonStyle())
                .disabled(!isValid)
        }
        .navigationTitle("Wake Address")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func save() {
        guard appModel.deviceStore.setManualWakeAddress(
            deviceID: deviceID,
            value: address
        ) else { return }

        dismiss()
    }
}
