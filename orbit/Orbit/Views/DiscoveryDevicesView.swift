import SwiftUI
import UIKit

struct DiscoveryView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppSettings.Keys.tvSetupDeferred) private var tvSetupDeferred = true

    private let showsCloseButton: Bool

    @State private var showManualAddress = false
    @State private var showPro = false
    @State private var manualAddress = ""
    @State private var showStillLooking = false
    @State private var selectingDeviceID: String?
    @State private var reconnectingSaved = false
    @State private var reconnectError: String?
    @State private var reconnectTask: Task<Void, Never>?
    @State private var selectionTask: Task<Void, Never>?
    @State private var manualTask: Task<Void, Never>?

    init(showsCloseButton: Bool = false) {
        self.showsCloseButton = showsCloseButton
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                VStack(spacing: 12) {
                    Image(systemName: "tv")
                        .font(
                            .system(
                                size: 22,
                                weight: .semibold
                            )
                        )
                        .frame(
                            width: 58,
                            height: 58
                        )
                        .background(
                            Circle()
                                .fill(Color.orbitSurface)
                        )
                        .orbitShadow(.panel)

                    VStack(spacing: 6) {
                        Text("Find Your TV")
                            .font(.largeTitle.bold())

                        Text(
                            "Supports Samsung Tizen, LG webOS, and Google TV / Android TV. Make sure your TV is on and connected to the same Wi-Fi as your iPhone."
                        )
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    }
                }
                .padding(.top, 18)
                .padding(.horizontal, 28)

                // One tap back into the TV used last, without waiting
                // for the network scan to finish.
                if let record = appModel.discovery.lastReachedRecord {
                    savedTVReconnectCard(record)
                }

                if appModel.discovery.isSearching {
                    ProgressView(
                        showStillLooking
                        ? "Still looking…"
                        : "Finding TVs…"
                    )
                    .padding(.top, 16)
                }

                if appModel.discovery.devices.isEmpty,
                   !appModel.discovery.isSearching {
                    VStack(spacing: 4) {
                        ContentUnavailableView {
                            Label(
                                "No TVs found yet",
                                systemImage: "tv"
                            )
                        } description: {
                            Text(
                                appModel.discovery
                                    .automaticSearchLimited
                                ? "Orbit couldn’t complete the search. If you tapped Don’t Allow earlier, turn on Local Network for Orbit in iPhone Settings, then return and scan again."
                                : (
                                    appModel.discovery
                                        .sawNetworkResponders
                                    ? "Orbit saw devices on your network, but none is a TV Orbit can control. Orbit supports Samsung Tizen, LG webOS and Google TV / Android TV — other systems, like many Daewoo, Vestel, JVC or Telefunken models, aren’t supported yet."
                                    : (
                                        appModel.discovery.lastError ??
                                        "Make sure the TV is on and using the same Wi-Fi as this iPhone, then scan again."
                                    )
                                )
                            )
                        } actions: {
                            Button("Scan Again") {
                                appModel.discovery
                                    .startScan()
                            }
                            .buttonStyle(
                                .borderedProminent
                            )
                            .tint(Color.orbitAccent)

                            if appModel.discovery
                                .automaticSearchLimited ||
                                appModel
                                    .localNetworkAccessLikelyDenied {
                                Button(
                                    "Open iPhone Settings"
                                ) {
                                    guard let url = URL(
                                        string:
                                            UIApplication
                                                .openSettingsURLString
                                    ) else {
                                        return
                                    }

                                    UIApplication
                                        .shared
                                        .open(url)
                                }
                            }
                        }

                        Button("Can’t find your TV?") {
                            showManualAddress = true
                        }
                        .foregroundStyle(.primary)
                        .font(
                            .subheadline.weight(
                                .semibold
                            )
                        )
                        .frame(minHeight: OrbitDesign.minimumTouchTarget)
                    }
                } else {
                    List(appModel.discovery.devices) { device in
                        Button {
                            guard selectingDeviceID == nil else {
                                return
                            }

                            selectingDeviceID = device.id

                            selectionTask = Task {
                                let accepted =
                                    await appModel.prepareSelection(
                                        device
                                    )

                                guard !Task.isCancelled else { return }
                                selectingDeviceID = nil
                                selectionTask = nil

                                if accepted {
                                    dismiss()
                                } else {
                                    showPro = true
                                }
                            }
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "tv")
                                    .font(
                                        .system(
                                            size: 15,
                                            weight: .semibold
                                        )
                                    )
                                    .frame(
                                        width: 36,
                                        height: 36
                                    )
                                    .background(
                                        Circle()
                                            .fill(
                                                Color.orbitSubtleSurface
                                            )
                                    )

                                VStack(
                                    alignment: .leading,
                                    spacing: 3
                                ) {
                                    HStack(spacing: 5) {
                                        Text(device.name)
                                            .font(.headline)

                                        if isSavedTV(device) {
                                            Image(systemName: "pin.fill")
                                                .font(
                                                    .system(
                                                        size: 10,
                                                        weight: .semibold
                                                    )
                                                )
                                                .foregroundStyle(.secondary)
                                        }
                                    }

                                    Text(
                                        savedCaption(for: device) ??
                                        device.platform.displayName
                                    )
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }

                                Spacer()

                                if selectingDeviceID == device.id {
                                    ProgressView()
                                } else {
                                    Image(systemName: "chevron.right")
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .foregroundStyle(.primary)
                            .padding(
                                .horizontal,
                                14
                            )
                            .padding(
                                .vertical,
                                12
                            )
                            .orbitRaisedPanel(
                                cornerRadius: 18
                            )
                        }
                        .buttonStyle(
                            OrbitPressStyle(
                                cornerRadius: 18
                            )
                        )
                        .disabled(
                            selectingDeviceID != nil &&
                            selectingDeviceID != device.id
                        )
                        .listRowInsets(
                            EdgeInsets(
                                top: 5,
                                leading: 20,
                                bottom: 5,
                                trailing: 20
                            )
                        )
                        .listRowBackground(
                            Color.clear
                        )
                        .listRowSeparator(.hidden)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }

                Spacer()

                VStack(spacing: 6) {
                    if appModel.discovery.isSearching ||
                        !appModel.discovery.devices.isEmpty {
                        Button("Can’t find your TV?") {
                            showManualAddress = true
                        }
                        .foregroundStyle(.primary)
                        .font(
                            .subheadline.weight(
                                .semibold
                            )
                        )
                        .frame(minHeight: OrbitDesign.minimumTouchTarget)
                    }

                    if appModel.currentDevice == nil {
                        Button("Later") {
                            tvSetupDeferred = true
                            dismiss()
                        }
                        .foregroundStyle(.secondary)
                        .font(
                            .subheadline.weight(
                                .semibold
                            )
                        )
                        .frame(minHeight: OrbitDesign.minimumTouchTarget)
                    }
                }
                .padding(.bottom, 16)
            }
            .background(Color.orbitBackground)
            .toolbar {
                if showsCloseButton {
                    ToolbarItem(
                        placement: .cancellationAction
                    ) {
                        Button("Close") {
                            dismiss()
                        }
                    }
                }
            }
            .task {
                appModel.discovery.startScan()
            }
            .task(id: appModel.discovery.isSearching) {
                showStillLooking = false

                guard appModel.discovery.isSearching else {
                    return
                }

                try? await Task.sleep(
                    nanoseconds: 2_000_000_000
                )

                guard !Task.isCancelled,
                      appModel.discovery.isSearching else {
                    return
                }

                showStillLooking = true
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .background {
                    cancelDiscoveryWork()
                    return
                }
                guard newPhase == .active,
                      !showManualAddress,
                      appModel.discovery.devices.isEmpty,
                      !appModel.discovery.isSearching else {
                    return
                }

                appModel.discovery.startScan()
            }
            .onDisappear { cancelDiscoveryWork() }
            .onChange(of: appModel.currentDevice?.id) {
                oldValue,
                newValue in

                guard showsCloseButton,
                      oldValue != newValue,
                      newValue != nil else {
                    return
                }

                dismiss()
            }
            .sheet(isPresented: $showPro) {
                PremiumView()
            }
            .sheet(isPresented: $showManualAddress) {
                manualConnectionSheet
                    .onDisappear {
                        manualTask?.cancel()
                        manualTask = nil
                    }
            }
        }
    }

    // One row per probed protocol family, with the sleep hint applied
    // when the wake port stayed silent but the remote service answered.
    private func diagnosticsRows(
        _ report: TVDiagnosticsReport
    ) -> [DiagnosticsRowModel] {
        let remoteServiceAnswered = report.openFindings.contains {
            $0.kind == .androidTVRemote || $0.kind == .androidTVPairing
        }

        return TVNetworkDiagnostics.serviceRows.map { row in
            let answered = report.openFindings.contains {
                $0.kind == row.kind
            }
            return DiagnosticsRowModel(
                id: row.kind,
                title: row.kind.meaning,
                ports: row.ports,
                answered: answered,
                note: TVNetworkDiagnostics.note(
                    for: row.kind,
                    answered: answered,
                    remoteServiceAnswered: remoteServiceAnswered
                )
            )
        }
    }

    private func isSavedTV(_ device: TVDevice) -> Bool {
        guard let record = appModel.discovery.lastReachedRecord else {
            return false
        }

        return record.platformRawValue ==
            device.platform.rawValue &&
            record.host.lowercased() ==
            device.host.lowercased()
    }

    private func savedCaption(for device: TVDevice) -> String? {
        guard isSavedTV(device),
              let date = appModel.discovery.lastReachedRecord?
                  .lastConnectedAt else {
            return nil
        }

        return "Last connected " +
            LastReachedTVStore.relativeCaption(for: date)
    }

    private func savedTVReconnectCard(
        _ record: LastReachedTVRecord
    ) -> some View {
        VStack(spacing: 10) {
            // While the direct attempt runs, the button gives way to a
            // same-shape capsule with a spinner.
            if reconnectingSaved {
                HStack(spacing: 10) {
                    ProgressView()
                        .tint(Color.orbitOnAccent)

                    Text("Connecting…")
                        .font(.headline)
                }
                .foregroundStyle(Color(uiColor: .systemBackground))
                .frame(maxWidth: .infinity)
                .frame(height: 66)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.orbitAccent)
                )
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Connecting to \(record.name)")

                Button("Cancel") {
                    cancelReconnect()
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(minHeight: OrbitDesign.minimumTouchTarget)
            } else {
                Button {
                    attemptReconnect(record)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "pin.fill")
                            .font(
                                .system(
                                    size: 14,
                                    weight: .semibold
                                )
                            )

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Reconnect to \(record.name)")
                                .font(.headline)

                            // The address the record points at, so the
                            // user can confirm which device this is.
                            Text(record.host)
                                .font(.caption2)
                                .opacity(0.75)

                            if let date = record.lastConnectedAt {
                                Text(
                                    "Last connected " +
                                    LastReachedTVStore.relativeCaption(
                                        for: date
                                    )
                                )
                                .font(.caption)
                                .opacity(0.8)
                            }
                        }

                        Spacer()

                        Image(systemName: "arrow.clockwise")
                            .font(
                                .system(
                                    size: 13,
                                    weight: .semibold
                                )
                            )
                    }
                    .foregroundStyle(Color(uiColor: .systemBackground))
                    .padding(.horizontal, 18)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(OrbitPrimaryButtonStyle(height: 66))
            }

            if let reconnectError {
                VStack(spacing: 6) {
                    Text(reconnectError)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    Button("Try Again") {
                        attemptReconnect(record)
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.bordered)
                    .tint(Color.orbitAccent)
                    .disabled(reconnectingSaved)
                }
                .padding(.horizontal, 8)
            }
        }
        .animation(.easeOut(duration: 0.15), value: reconnectingSaved)
        .padding(.horizontal, 28)
    }

    private func attemptReconnect(
        _ record: LastReachedTVRecord
    ) {
        guard !reconnectingSaved else { return }

        Haptics.shared.tap()
        reconnectError = nil

        guard let device = LastReachedTVStore.makeDevice(
            from: record
        ) else {
            reconnectError =
                "This saved TV isn’t supported in this version of Orbit."
            return
        }

        reconnectingSaved = true

        reconnectTask = Task {
            // Reach the TV first: if none of its own remote ports
            // answer, the direct connection cannot succeed — name the
            // likely cause instead of failing further in.
            let reached = await LastReachedTVStore.isReachable(record)

            guard !Task.isCancelled else { return }

            guard reached else {
                reconnectingSaved = false
                reconnectError =
                    "Orbit couldn’t reach the TV at \(record.host). It may be off or on a different Wi-Fi network."
                return
            }

            let accepted = await appModel.prepareSelection(
                device
            )

            guard !Task.isCancelled else { return }

            reconnectingSaved = false

            if accepted {
                dismiss()
            } else {
                showPro = true
            }
        }
    }

    /// Stops the in-flight attempt and restores the Reconnect button.
    private func cancelReconnect() {
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectingSaved = false
    }

    private func cancelDiscoveryWork() {
        appModel.discovery.stopScan()
        cancelReconnect()
        selectionTask?.cancel()
        selectionTask = nil
        selectingDeviceID = nil
        manualTask?.cancel()
        manualTask = nil
    }

    private var manualConnectionSheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Form {
                    Section("TV address") {
                        TextField(
                            "e.g. 192.168.1.24",
                            text: $manualAddress
                        )
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                        Text(
                            "This is the number your TV uses on your home Wi-Fi."
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                        if appModel.discovery.isSearching {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("Checking this TV…")
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if let error = appModel.discovery.lastError {
                            Text(error)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let report = appModel.discovery.lastDiagnostics {
                        Section {
                            ForEach(
                                diagnosticsRows(report)
                            ) { row in
                                TVDiagnosticRow(
                                    title: row.title,
                                    portsLabel: TVDiagnosticRow
                                        .portLabel(row.ports),
                                    answered: row.answered,
                                    note: row.note
                                )
                            }

                            if report.legacyAndroidTVServices > 0 {
                                TVDiagnosticRow(
                                    title: "Older Android TV protocol",
                                    portsLabel: nil,
                                    answered: true,
                                    note: "Found on your network — an older Android TV box. This version can’t pair with it."
                                )
                            }

                            if let detail = report.detail {
                                Text(detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Button("Try again") {
                                manualTask?.cancel()
                                manualTask = Task {
                                    await appModel.discovery.retryDiagnostics()
                                }
                            }
                            .font(.subheadline.weight(.semibold))
                            .buttonStyle(.bordered)
                            .tint(Color.orbitAccent)
                            .disabled(
                                appModel.discovery.isSearching
                            )
                        } header: {
                            Text("What Orbit checked")
                        } footer: {
                            Text(
                                "Each row is the port a TV brand’s remote control uses. A row with no answer usually means that brand isn’t this TV."
                            )
                        }
                    }

                    Section {
                        TVAddressHelpRow(
                            brand: "Samsung",
                            path:
                                "Settings → Connection or General → Network → Network Status → IP Settings"
                        )

                        TVAddressHelpRow(
                            brand: "LG",
                            path:
                                "Settings → Network → Wi-Fi Connection → your Wi-Fi network"
                        )

                        TVAddressHelpRow(
                            brand: "Google TV",
                            path:
                                "Settings → Network & Internet → your Wi-Fi network"
                        )
                    } header: {
                        Text("Where to find it")
                    } footer: {
                        Text(
                            "Menu names can vary slightly by TV model."
                        )
                    }
                }
                .scrollContentBackground(.hidden)
                .background(Color.orbitBackground)

                Button("Connect") {
                    manualTask?.cancel()
                    manualTask = Task {
                        if let device =
                            await appModel.discovery
                                .addManualTV(
                                    host: manualAddress
                                ) {
                            guard !Task.isCancelled else { return }
                            let accepted = await appModel.prepareSelection(device)
                            guard !Task.isCancelled else { return }
                            if accepted {
                                showManualAddress = false
                                dismiss()
                            } else {
                                showManualAddress = false
                                showPro = true
                            }
                        }
                    }
                }
                .buttonStyle(OrbitPrimaryButtonStyle())
                .disabled(
                    appModel.discovery.isSearching ||
                    manualAddress
                        .trimmingCharacters(
                            in: .whitespacesAndNewlines
                        )
                        .isEmpty
                )
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
            }
            .background(
                Color.orbitBackground
                    .ignoresSafeArea()
            )
            .navigationTitle("Enter TV Address")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(
                    placement: .cancellationAction
                ) {
                    Button("Cancel") {
                        showManualAddress = false
                    }
                }
            }
        }
        .presentationDetents([.large])
    }
}

private struct DiagnosticsRowModel: Identifiable {
    let id: TVServiceKind
    let title: String
    let ports: [UInt16]
    let answered: Bool
    let note: String
}

private struct TVDiagnosticRow: View {
    let title: String
    let portsLabel: String?
    let answered: Bool
    let note: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(
                systemName: answered
                    ? "checkmark.circle.fill" : "circle.slash.fill"
            )
            .foregroundStyle(
                answered ? Color.orbitSuccess : Color.secondary
            )
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline)

                if let portsLabel {
                    Text(portsLabel)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    static func portLabel(_ ports: [UInt16]) -> String {
        let list = ports.map(String.init).joined(separator: " · ")
        return ports.count == 1 ? "port \(list)" : "ports \(list)"
    }
}

private struct TVAddressHelpRow: View {
    let brand: String
    let path: String

    var body: some View {
        VStack(
            alignment: .leading,
            spacing: 4
        ) {
            Text(brand)
                .font(.headline)

            Text(path)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

struct DevicesView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    @State private var showAddTV = false
    @State private var showPremium = false
    @State private var showRooms = false
    @State private var forgetCandidate: TVDevice?
    @State private var wakeAddressDevice: TVDevice?

    var body: some View {
        NavigationStack {
            List {
                Section("Your TVs") {
                    ForEach(appModel.deviceStore.availableDevices) { device in
                        Button {
                            if appModel.activate(device) {
                                dismiss()
                            } else {
                                showPremium = true
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "tv")
                                    .font(
                                        .system(
                                            size: 14,
                                            weight: .semibold
                                        )
                                    )
                                    .frame(
                                        width: 34,
                                        height: 34
                                    )
                                    .background(
                                        Circle()
                                            .fill(
                                                Color.orbitSubtleSurface
                                            )
                                    )

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 5) {
                                        Text(device.name)
                                        if isSavedTV(device) {
                                            Image(systemName: "pin.fill")
                                                .font(.system(size: 9, weight: .semibold))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Text(
                                        savedCaption(for: device) ??
                                        (device.roomName ?? device.platform.displayName)
                                    )
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }

                                Spacer()

                                if appModel.deviceStore.selectedDeviceID == device.id {
                                    Image(systemName: "checkmark.circle.fill")
                                } else if !appModel.canUse(device) {
                                    HStack(spacing: 5) {
                                        Image(systemName: "lock.fill")
                                        Text("Pro")
                                            .font(.caption.weight(.semibold))
                                    }
                                    .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .foregroundStyle(.primary)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if isSavedTV(device) {
                                Button(role: .destructive) {
                                    forgetCandidate = device
                                } label: {
                                    Label("Forget TV", systemImage: "pin.slash")
                                }
                            }
                        }
                    }
                }

                if let device = appModel.currentDevice,
                   appModel.pairedHistoryIDs.contains(device.id),
                   TVReconnectIdentity.expectedID(for: device) == device.id {
                    Section {
                        Button {
                            wakeAddressDevice = device
                        } label: {
                            Label("Wake address", systemImage: "power")
                        }
                    } footer: {
                        Text("Optional Ethernet MAC address for waking your paired TV. Not all TVs allow network wake.")
                    }
                }

                Section {
                    Button {
                        // Free users must be able to find their existing TV
                        // again after DHCP/IP changes. The one-TV rule is
                        // enforced when a candidate is identified/selected,
                        // not at the entrance to discovery.
                        showAddTV = true
                    } label: {
                        Label("Add or Find TV", systemImage: "plus")
                    }

                    Button {
                        if appModel.purchases.isPremium {
                            showRooms = true
                        } else {
                            showPremium = true
                        }
                    } label: {
                        HStack {
                            Label("Rooms", systemImage: "house")
                            Spacer()
                            if !appModel.purchases.isPremium {
                                Text("Pro")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                if !appModel.purchases.isPremium {
                    Section {
                        Text("Free includes one TV and every essential remote control. Orbit Pro adds multiple TVs, rooms, customization, and favorites.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.orbitBackground)
            .navigationTitle("Devices")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $showAddTV) {
                DiscoveryView(showsCloseButton: true)
            }
            .sheet(isPresented: $showPremium) {
                PremiumView()
            }
            .sheet(isPresented: $showRooms) {
                RoomAssignmentsView()
            }
            .sheet(item: $wakeAddressDevice) { device in
                TVWakeAddressView(device: device)
            }
            .alert(
                "Forget this TV?",
                isPresented: Binding(
                    get: { forgetCandidate != nil },
                    set: { if !$0 { forgetCandidate = nil } }
                )
            ) {
                Button("Forget TV", role: .destructive) {
                    appModel.discovery.forgetLastReachedTV()
                    forgetCandidate = nil
                }

                Button("Cancel", role: .cancel) {
                    forgetCandidate = nil
                }
            } message: {
                Text("Orbit will stop trying this TV first when the app opens. You can always find it again with a scan.")
            }
        }
    }

    private func isSavedTV(_ device: TVDevice) -> Bool {
        guard let record = appModel.discovery.lastReachedRecord else {
            return false
        }

        return record.platformRawValue == device.platform.rawValue &&
            record.host.lowercased() == device.host.lowercased()
    }

    private func savedCaption(for device: TVDevice) -> String? {
        guard isSavedTV(device),
              let date = appModel.discovery.lastReachedRecord?
                  .lastConnectedAt else {
            return nil
        }

        return "Last connected " +
            LastReachedTVStore.relativeCaption(for: date)
    }
}

private struct TVWakeAddressView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    let device: TVDevice
    @State private var address: String

    init(device: TVDevice) {
        self.device = device
        _address = State(initialValue: device.manualWakeMAC ?? "")
    }

    private var valid: Bool {
        address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            TVMACAddress.bytes(address) != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("00:11:22:33:44:55", text: $address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.asciiCapable)
                        .accessibilityLabel("Ethernet MAC address")
                } header: {
                    Text(device.name)
                } footer: {
                    Text("Enter the MAC address shown in your TV’s network settings, or leave blank to clear it. Orbit only attempts network wake when you request Reconnect.")
                }
            }
            .navigationTitle("Wake address")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard appModel.pairedHistoryIDs.contains(device.id),
                              appModel.deviceStore.setManualWakeAddress(deviceID: device.id, value: address) else { return }
                        dismiss()
                    }
                    .disabled(!valid)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct RoomAssignmentsView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    @State private var editingDeviceID: String?
    @State private var roomName = ""
    @State private var showRoomEditor = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(
                        appModel.deviceStore.availableDevices
                    ) { device in
                        Button {
                            editingDeviceID = device.id
                            roomName = device.roomName ?? ""
                            showRoomEditor = true
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "tv")
                                    .font(
                                        .system(
                                            size: 14,
                                            weight: .semibold
                                        )
                                    )
                                    .frame(
                                        width: 34,
                                        height: 34
                                    )
                                    .background(
                                        Circle()
                                            .fill(
                                                Color.orbitSubtleSurface
                                            )
                                    )

                                VStack(
                                    alignment: .leading,
                                    spacing: 2
                                ) {
                                    Text(device.name)

                                    Text(
                                        device.roomName ??
                                        "No room assigned"
                                    )
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }

                                Spacer()

                                Image(systemName: "chevron.right")
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                } footer: {
                    Text("Room names stay on this iPhone and make it easier to tell your TVs apart.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.orbitBackground)
            .navigationTitle("Rooms")
            .toolbar {
                ToolbarItem(
                    placement: .cancellationAction
                ) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .alert(
                "Assign Room",
                isPresented: $showRoomEditor
            ) {
                TextField(
                    "Living Room",
                    text: $roomName
                )

                Button("Clear") {
                    if let editingDeviceID {
                        appModel.deviceStore.setRoomName(
                            for: editingDeviceID,
                            to: nil
                        )
                    }
                }

                Button("Save") {
                    if let editingDeviceID {
                        appModel.deviceStore.setRoomName(
                            for: editingDeviceID,
                            to: roomName
                        )
                    }
                }

                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Give this TV a room name.")
            }
        }
    }
}
