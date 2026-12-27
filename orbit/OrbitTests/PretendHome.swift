import Foundation
@testable import Orbit

// A home network that exists only in the tests, with TVs that remember who
// they are, who may control them and what was pressed. Each speaks the same
// messages as the real brand, and each can misbehave in the same ways.
//
// Android TV has its own stand-in, FakeAndroidBox, which speaks real TLS.

/// What can go wrong between Orbit and a TV.
enum TVFault: String, CaseIterable {
    /// Nothing listens at the address.
    case refused
    /// The connection breaks before the answer.
    case lost
    /// The message arrives, and then the connection breaks.
    case lostAfterArriving
    /// Nobody answers, until the time is up.
    case timesOut
    case garbage
    /// Half of the right answer.
    case cutShort
    /// The right answer, followed by far more than any TV sends.
    case tooLong
    /// Another device's web page.
    case webPage
    case serverError
}

final class PretendSet: @unchecked Sendable {
    let platform: TVPlatform
    let serial: String
    private let lock = NSLock()
    private var _fault: TVFault?
    private var _faultyPresses: TVFault?
    private var _isHanging = false
    private var _presses: [String] = []
    private var _keysSeen: [String] = []
    private var _orders = 0
    private var _allowed: Set<String> = []
    private var _asked = 0

    /// `serial` is twelve hex digits, which suits every brand.
    init(_ platform: TVPlatform, serial: String) {
        self.platform = platform
        self.serial = serial
    }

    private func locked<T>(_ work: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return work() }

    /// Goes wrong in every answer.
    var fault: TVFault? { get { locked { _fault } } set { locked { _fault = newValue } } }
    /// Goes wrong only when a button is pressed.
    var faultyPresses: TVFault? { get { locked { _faultyPresses } } set { locked { _faultyPresses = newValue } } }
    /// Takes messages and never answers, like a TV that froze.
    var isHanging: Bool { get { locked { _isHanging } } set { locked { _isHanging = newValue } } }
    var presses: [String] { locked { _presses } }
    /// Everything that asked the TV to do something, buttons included.
    var orders: Int { locked { _orders } }
    func noteOrder() { locked { _orders += 1 } }
    /// Pairing keys that phones showed this TV.
    var keysSeen: [String] { locked { _keysSeen } }
    /// How often it had to ask its viewer about a new phone.
    var timesAsked: Int { locked { _asked } }

    func press(_ what: String) { locked { _presses.append(what) } }
    func forgetEveryPhone() { locked { _allowed = [] } }
    func admits(_ key: String) -> Bool { locked { _keysSeen.append(key); return _allowed.contains(key) } }
    func allowNewPhone() -> String {
        locked { _asked += 1; let key = "key-\(serial)-\(_asked)"; _allowed.insert(key); return key }
    }
    func faultNow(isPress: Bool) -> TVFault? { locked { _fault ?? (isPress ? _faultyPresses : nil) } }

    /// Brands that pair hand out a key. The others trust the home network.
    var pairs: Bool { [.samsung, .lgWebOS, .vizio].contains(platform) }
}

/// Which TV is at which address right now.
final class PretendHome: @unchecked Sendable {
    static let shared = PretendHome()
    private let lock = NSLock()
    private var sets: [String: PretendSet] = [:]

    func put(_ set: PretendSet?, at host: String) { lock.lock(); sets[host] = set; lock.unlock() }
    func set(at host: String?) -> PretendSet? { lock.lock(); defer { lock.unlock() }; return host.flatMap { sets[$0] } }

    /// Keeps the brand's own time limits.
    private static func session(_ configuration: URLSessionConfiguration) -> URLSession {
        configuration.protocolClasses = [PretendWire.self]
        return URLSession(configuration: configuration)
    }
    @Sendable static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PretendWire.self]
        return configuration
    }

    /// The real adapter of a brand, plugged into this network.
    @MainActor
    static func adapter(
        _ platform: TVPlatform, host: String, expecting id: String? = nil
    ) -> TVControlling {
        let prefixes: [TVPlatform: String] = [
            .samsung: "samsung", .lgWebOS: "lg", .vizio: "vizio", .philips: "philips", .panasonic: "panasonic", .vestel: "vestel"
        ]
        let device = TVDevice(id: id ?? "\(prefixes[platform]!)-\(host)", name: "TV", platform: platform, host: host)
        let http = VestelHTTP(configuration: configuration)
        switch platform {
        case .samsung:
            let adapter = SamsungTizenAdapter(device: device, expectedIdentity: id, restSession: session(SamsungTizenAdapter.restConfiguration()))
            adapter.soundReader.http = http
            adapter.makeTransport = { JSONWebSocketTransport(channel: PretendChannel($0)) }
            return adapter
        case .lgWebOS:
            let adapter = LGWebOSAdapter(device: device, expectedIdentity: id)
            adapter.makeTransport = { JSONWebSocketTransport(channel: PretendChannel($0)) }
            adapter.makePointer = { PretendChannel($0) }
            return adapter
        case .vizio:
            let adapter = VizioSmartCastAdapter(device: device, expectedIdentity: id)
            adapter.makeTestSession = { (session(VizioSmartCastAdapter.configuration()), "certificate-of-\(shared.set(at: host)?.serial ?? "nobody")") }
            return adapter
        case .philips: return PhilipsJointSpaceV1Adapter(device: device, expectedIdentity: id, session: session(PhilipsJointSpaceV1Adapter.configuration()))
        case .panasonic: return PanasonicVieraAdapter(device: device, expectedIdentity: id, http: http)
        default: return VestelTVAdapter(device: device, expectedIdentity: id, http: http, isReachable: { _, _ in true })
        }
    }
}

// MARK: Web requests

final class PretendWire: URLProtocol, @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var stopped = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { lock.lock(); stopped = true; lock.unlock() }

    override func startLoading() {
        guard let tv = PretendHome.shared.set(at: request.url?.host) else { return fail(.cannotConnectToHost) }
        let body = Self.body(of: request)
        let isPress = PretendAnswers.isPress(request, body: body)
        let fault = tv.faultNow(isPress: isPress)
        if fault == .refused { return fail(.cannotConnectToHost) }
        if fault == .lost { return fail(.networkConnectionLost) }
        if tv.isHanging { return }
        var (status, answer, headers) = PretendAnswers.reply(of: tv, to: request, body: body, counts: fault != .serverError)
        switch fault {
        case .timesOut: return fail(.timedOut)
        case .lostAfterArriving: return fail(.networkConnectionLost)
        case .garbage: answer = "\u{0}\u{1}{\"]<\u{fffd}"
        case .cutShort: answer = String(answer.prefix(answer.count / 2))
        case .tooLong: answer += String(repeating: " ", count: 9_000_000)
        case .webPage: answer = "<html><body>Welcome to your router</body></html>"
        case .serverError: (status, answer) = (500, "")
        default: break
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.001) { [self, status, answer, headers] in
            lock.lock(); defer { lock.unlock() }
            guard !stopped, let url = request.url else { return }
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(answer.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private func fail(_ code: URLError.Code) { client?.urlProtocol(self, didFailWithError: URLError(code)) }

    private static func body(of request: URLRequest) -> String {
        if let data = request.httpBody { return String(decoding: data, as: UTF8.self) }
        guard let stream = request.httpBodyStream else { return "" }
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = max(0, stream.read(&buffer, maxLength: buffer.count))
        return String(decoding: buffer.prefix(count), as: UTF8.self)
    }
}

private enum PretendAnswers {
    typealias Reply = (status: Int, body: String, headers: [String: String])

    static func isPress(_ request: URLRequest, body: String) -> Bool {
        let path = request.url?.path ?? ""
        return request.httpMethod != "GET" &&
            (path.hasPrefix("/key_command") || path == "/1/input/key" || body.contains("X_KeyEvent") || body.contains("<key code"))
    }

    static func reply(of tv: PretendSet, to request: URLRequest, body: String, counts: Bool) -> Reply {
        let path = request.url!.path, host = request.url!.host!
        if request.httpMethod != "GET", counts { tv.noteOrder() }
        if isPress(request, body: body), counts, tv.platform != .vizio { tv.press(body) }
        switch (tv.platform, path) {
        case (.samsung, "/api/v2/"), (.samsung, "/api/v2"):
            return (200, #"{"device":{"OS":"Tizen","id":"uuid:\#(tv.serial)","name":"TV","modelName":"QE55","PowerState":"on"}}"#, [:])

        case (.philips, "/1/system"):
            return (200, #"{"serialnumber":"S\#(tv.serial.uppercased())","model":"55PFL6007T/12","name":"TV","softwareversion":"1"}"#, [:])
        case (.philips, "/1/sources"): return (200, #"{"hdmi1":{"name":"HDMI 1"}}"#, [:])
        case (.philips, "/1/input/key"): return (200, "Ok", [:])

        case (.panasonic, "/nrc/ddd.xml"):
            return (200, "<root><device><friendlyName>TV</friendlyName><manufacturer>Panasonic</manufacturer>"
                + "<UDN>uuid:4D454930-0200-1000-8001-\(tv.serial)</UDN></device></root>", [:])
        case (.panasonic, "/nrc/sdd_0.xml"):
            return (200, "<scpd><actionList><action><name>X_SendKey</name></action></actionList></scpd>", [:])
        case (.panasonic, "/nrc/control_0"): return (200, "<ok/>", [:])

        case (.vestel, "/dd.xml") where request.url!.port == 56_790:
            let mac = stride(from: 0, to: 12, by: 2).map { String(tv.serial.dropFirst($0).prefix(2)) }.joined(separator: ":")
            return (200, "<?xml version=\"1.0\"?><root xmlns=\"urn:schemas-upnp-org:device-1-0\"><device>"
                + "<deviceType>urn:schemas-upnp-org:device:tvdevice:1</deviceType><friendlyName>DAEWOO</friendlyName>"
                + "<manufacturer>Vestel</manufacturer><modelName>TV</modelName><UDN>uuid:one</UDN>"
                + "<locale><mac>\(mac)</mac></locale></device></root>", ["Application-URL": "http://\(host):56789/apps/"])
        case (.vestel, "/apps/SmartCenter"): return (200, "running", [:])

        case (.vizio, _): return vizio(tv, path: path, body: body, key: request.value(forHTTPHeaderField: "AUTH"), counts: counts)
        default: return (404, "", [:])
        }
    }

    private static func vizio(_ tv: PretendSet, path: String, body: String, key: String?, counts: Bool) -> Reply {
        func ok(_ items: String = "") -> Reply { (200, #"{"STATUS":{"RESULT":"SUCCESS"}\#(items)}"#, [:]) }
        switch path {
        case "/state/device/deviceinfo":
            return ok(#","ITEMS":[{"VALUE":{"SETTINGS_ROOT":"tv_settings","MODEL_NAME":"V555","SYSTEM_INFO":{"SERIAL_NUMBER":"\#(tv.serial)"}}}]"#)
        case "/state/device/power_mode": return ok(#","ITEMS":[{"CNAME":"power_mode","VALUE":1}]"#)
        case "/pairing/start": return ok(#","ITEM":{"CHALLENGE_TYPE":1,"PAIRING_REQ_TOKEN":77}"#)
        case "/pairing/pair":
            guard body.contains(#""1234""#) else { return (200, #"{"STATUS":{"RESULT":"CHALLENGE_INCORRECT"}}"#, [:]) }
            return ok(#","ITEM":{"AUTH_TOKEN":"\#(tv.allowNewPhone())"}"#)
        default:
            guard let key, tv.admits(key) else { return (200, #"{"STATUS":{"RESULT":"REQUIRES_PAIRING"}}"#, [:]) }
            if path.hasPrefix("/key_command"), counts { tv.press(body) }
            return ok()
        }
    }
}

// MARK: Permanent connections

/// The connection that Samsung and LG TVs keep open.
@MainActor
final class PretendChannel: JSONWebSocketChannel {
    private struct Broken: Error {}
    /// Every connection made since the test started, to look for leftovers.
    static var all: [WeakChannel] = []
    struct WeakChannel { weak var channel: PretendChannel? }
    static var openCount: Int { all.filter { $0.channel?.isClosed == false }.count }

    private let tv: PretendSet?
    private let url: URL
    private var mayPress = false
    private(set) var isClosed = false
    private var inbox: [Result<URLSessionWebSocketTask.Message, Error>] = []
    private var waiter: CheckedContinuation<URLSessionWebSocketTask.Message, Error>?

    init(_ url: URL) {
        self.url = url
        tv = PretendHome.shared.set(at: url.host)
        Self.all.append(WeakChannel(channel: self))
    }

    func resume() {
        guard let tv, tv.fault != .refused else { return fail() }
        guard tv.platform == .samsung else { mayPress = url.path.hasPrefix("/pointer"); return }
        let key = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "token" }?.value
        if let key, !tv.admits(key) { return answer(#"{"event":"ms.channel.unauthorized"}"#) }
        mayPress = true
        answer(#"{"event":"ms.channel.connect","data":{"token":"\#(key ?? tv.allowNewPhone())"}}"#)
    }

    func cancel(with code: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        isClosed = true
        waiter?.resume(throwing: CancellationError())
        waiter = nil
    }

    func receive() async throws -> URLSessionWebSocketTask.Message {
        if isClosed { throw CancellationError() }
        if !inbox.isEmpty { return try inbox.removeFirst().get() }
        return try await withCheckedThrowingContinuation { waiter = $0 }
    }

    func sendPing(pongReceiveHandler: @escaping @Sendable (Error?) -> Void) {
        if tv?.isHanging != true { pongReceiveHandler(isClosed ? Broken() : nil) }
    }

    func send(_ message: URLSessionWebSocketTask.Message, completionHandler: @escaping @Sendable (Error?) -> Void) {
        guard let tv, !isClosed, case .string(let text) = message else { return completionHandler(Broken()) }
        let root = (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
        let isPress = text.hasPrefix("type:button") || root["method"] as? String == "ms.remote.control"
        let fault = tv.faultNow(isPress: isPress)
        if fault == .refused || fault == .lost { completionHandler(Broken()); return fail() }
        if fault == .timesOut || tv.isHanging { return }
        completionHandler(nil)
        if isPress {
            if mayPress { tv.press(text) }
            if fault != nil { fail() }
            return
        }
        guard tv.platform == .lgWebOS, let id = root["id"] as? String else { return }
        switch root["type"] as? String {
        case "hello": answer(#"{"type":"hello","id":"\#(id)","payload":{"deviceUUID":"\#(tv.serial)"}}"#)
        case "register":
            if let key = (root["payload"] as? [String: Any])?["client-key"] as? String {
                answer(tv.admits(key) ? #"{"type":"registered","id":"\#(id)","payload":{"client-key":"\#(key)"}}"#
                    : #"{"type":"error","id":"\#(id)","error":"401 insufficient permissions"}"#)
            } else {
                answer(#"{"type":"response","id":"\#(id)","payload":{"pairingType":"PROMPT","returnValue":true}}"#)
                answer(#"{"type":"registered","id":"\#(id)","payload":{"client-key":"\#(tv.allowNewPhone())"}}"#)
            }
        default:
            let path = (root["uri"] as? String)?.hasSuffix("getPointerInputSocket") == true
                ? #","socketPath":"wss://\#(url.host!):3001/pointer""# : ""
            answer(#"{"type":"response","id":"\#(id)","payload":{"returnValue":true\#(path)}}"#)
        }
    }

    /// The TV hangs up without a goodbye.
    func fail() { deliver(.failure(Broken())) }

    private func answer(_ text: String) {
        guard let tv, !tv.isHanging else { return }
        switch tv.fault {
        case .timesOut: return
        case .lostAfterArriving, .lost, .refused, .serverError: fail()
        case .garbage: deliver(.success(.string("\u{0}{\"]<")))
        case .cutShort: deliver(.success(.string(String(text.prefix(text.count / 2)))))
        case .tooLong: deliver(.failure(Broken())) // The system ends such a connection itself.
        case .webPage: deliver(.success(.string("<html></html>")))
        case nil: deliver(.success(.string(text)))
        }
    }

    private func deliver(_ result: Result<URLSessionWebSocketTask.Message, Error>) {
        if let waiter {
            self.waiter = nil
            waiter.resume(with: result)
        } else {
            inbox.append(result)
        }
    }
}
