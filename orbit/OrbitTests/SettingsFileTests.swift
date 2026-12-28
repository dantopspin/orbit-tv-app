import XCTest
@testable import Orbit

/// The settings file: what may leave this iPhone, and what a strange file can do.
@MainActor
final class SettingsFileTests: XCTestCase {
    private let keys = [
        AppSettings.Keys.savedDevices, AppSettings.Keys.selectedDeviceID, AppSettings.Keys.freeDeviceID,
        AppSettings.Keys.lastConnectedAt, AppSettings.Keys.lastReachedTV, AppSettings.Keys.remoteFavorites,
        AppSettings.Keys.remoteCustomization, AppSettings.Keys.remoteFavorites + ".unreadable", "orbit.importedTVs"
    ]
    private let netflix = RemoteFavorite(kind: .app, targetID: "netflix", name: "Netflix")
    private let hdmi = RemoteFavorite(kind: .input, targetID: "hdmi1", name: "HDMI 1")

    override func setUp() async throws { keys.forEach(UserDefaults.standard.removeObject) }
    override func tearDown() async throws { keys.forEach(UserDefaults.standard.removeObject) }

    private func file(_ tvs: [OrbitSettingsFile.TV], remote: RemoteCustomizationPreferences = .init()) -> OrbitSettingsFile {
        OrbitSettingsFile(remote: remote, tvs: tvs)
    }

    private func tv(_ id: String = "samsung-one", name: String = "Big TV", room: String? = "Den") -> OrbitSettingsFile.TV {
        .init(id: id, platform: .samsung, name: name, room: room, favorites: [netflix])
    }

    private func connect(_ model: AppModel, to device: TVDevice) async {
        model.makeAdapter = { device, _ in PretendTV(device) }
        model.deviceStore.addOrUpdate(device)
        model.connect()
        for _ in 0..<600 where !(model.connectionState == .connected && model.hasConnectedBefore(device.id)) {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(model.hasConnectedBefore(device.id))
    }

    private let device = TVDevice(
        id: "samsung-one", name: "Samsung TV", platform: .samsung, host: "192.0.2.7", macAddresses: ["a4:11:22:33:44:55"]
    )

    func testTheFileHasNoAddressAndComesBackTheSame() throws {
        let model = AppModel.offline()
        model.deviceStore.addOrUpdate(device)
        model.deviceStore.setRoomName(for: device.id, to: "Den")
        model.favorites.add([netflix, hdmi], for: device.id)
        // Its ID is only its address, so it says nothing on another iPhone.
        model.deviceStore.addOrUpdate(TVDevice(id: "samsung-192.0.2.8", name: "Unproven", platform: .samsung, host: "192.0.2.8"))
        model.customization.setShowInput(false)

        let data = try model.settingsFile().encoded()
        let text = String(decoding: data, as: UTF8.self)
        for secret in ["192.0.2", "a4:11", "Unproven"] { XCTAssertFalse(text.contains(secret), secret) }
        let read = try OrbitSettingsFile.read(data)
        XCTAssertEqual(read, model.settingsFile())
        XCTAssertEqual(read.tvs, [.init(
            id: device.id, platform: .samsung, name: "Samsung TV", room: "Den", favorites: [netflix, hdmi]
        )])
        XCTAssertFalse(read.remote.showInput)
    }

    func testStrangeFilesAreRefused() throws {
        func problem(_ data: Data) -> OrbitSettingsFile.Problem? {
            do { _ = try OrbitSettingsFile.read(data); return nil } catch { return error as? OrbitSettingsFile.Problem }
        }
        XCTAssertEqual(problem(Data(count: OrbitSettingsFile.largestSize + 1)), .tooLarge)
        XCTAssertEqual(problem(Data("hello".utf8)), .notReadable)
        XCTAssertEqual(problem(Data(#"{"version":0}"#.utf8)), .notReadable)
        XCTAssertEqual(problem(Data(#"{"version":2,"rooms":[]}"#.utf8)), .newerVersion)

        var long = tv()
        long.favorites = Array(repeating: netflix, count: OrbitSettingsFile.mostFavorites + 1)
        let bad = [
            tv(name: ""), tv(name: "a\nb"), tv(room: String(repeating: "x", count: 201)), tv("lg-one"),
            tv("samsung-192.168.1.4"), tv("samsung-"), long
        ]
        for tv in bad { XCTAssertEqual(problem(try file([tv]).encoded()), .notReadable, "\(tv.id) \(tv.name)") }
        let many = (0...OrbitSettingsFile.mostTVs).map { tv("samsung-n\($0)") }
        XCTAssertEqual(problem(try file(many).encoded()), .notReadable)
        XCTAssertEqual(try OrbitSettingsFile.read(file([tv(), tv(name: "Copy")]).encoded()).tvs, [tv()])
    }

    func testAnImportedTVWaitsUntilTheRealOneIsConnected() async {
        let model = AppModel.offline()
        XCTAssertEqual(model.importSettings(file([tv()])), .init(completed: 0, waiting: 1))
        // The file adds no TV and takes no Free place.
        XCTAssertEqual(model.deviceStore.devices, [])
        XCTAssertNil(UserDefaults.standard.string(forKey: AppSettings.Keys.freeDeviceID))

        await connect(model, to: device)
        XCTAssertEqual(model.deviceStore.devices.first?.name, "Big TV")
        XCTAssertEqual(model.deviceStore.devices.first?.roomName, "Den")
        XCTAssertEqual(model.favorites.favorites(for: device.id, kind: .app), [netflix])
        XCTAssertNil(UserDefaults.standard.object(forKey: "orbit.importedTVs"))
        model.forget(device)
    }

    func testAnotherTVGetsNothing() async {
        let model = AppModel.offline()
        model.importSettings(file([tv()]))
        let other = TVDevice(id: "samsung-two", name: "Other", platform: .samsung, host: "192.0.2.7")
        await connect(model, to: other)
        XCTAssertEqual(model.deviceStore.devices.first?.name, "Other")
        XCTAssertEqual(model.favorites.favorites(for: other.id, kind: .app), [])
        model.forget(other)
    }

    func testNothingTheUserSetIsReplaced() async {
        let model = AppModel.offline()
        await connect(model, to: device)
        model.deviceStore.rename(device, to: "Mine")
        model.deviceStore.setRoomName(for: device.id, to: "Kitchen")
        model.favorites.add([hdmi], for: device.id)
        model.customization.setShowApps(false)

        var remote = RemoteCustomizationPreferences()
        remote.showInput = false
        let theirs = file([tv()], remote: remote)
        XCTAssertEqual(model.importSettings(theirs), .init(completed: 1, waiting: 0, keptOwnRemote: true))
        XCTAssertEqual(model.importSettings(theirs), .init(completed: 1, waiting: 0, keptOwnRemote: true))
        XCTAssertEqual(model.deviceStore.devices.first?.name, "Mine")
        XCTAssertEqual(model.deviceStore.devices.first?.roomName, "Kitchen")
        XCTAssertEqual(model.favorites.favoritesByDevice[device.id], [hdmi, netflix])
        XCTAssertFalse(model.customization.preferences.showApps)
        model.importSettings(theirs, replacingRemote: true)
        XCTAssertEqual(model.customization.preferences, remote)
        model.forget(device)
    }

    /// Such as after going back from a newer version of the app.
    func testUnreadableFavoritesAreSetAsideBeforeTheNextChange() {
        let newer = Data(#"{"samsung-one":[{"kind":"channel","targetID":"1","name":"One"}]}"#.utf8)
        UserDefaults.standard.set(newer, forKey: AppSettings.Keys.remoteFavorites)
        RemoteFavoritesStore().toggle(deviceID: "samsung-one", favorite: netflix)
        XCTAssertEqual(UserDefaults.standard.data(forKey: AppSettings.Keys.remoteFavorites + ".unreadable"), newer)
        XCTAssertEqual(RemoteFavoritesStore().favoritesByDevice, ["samsung-one": [netflix]])
    }
}
