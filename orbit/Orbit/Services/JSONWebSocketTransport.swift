import Foundation

// The production channel is a thin URLSession wrapper; deterministic tests
// can inject a channel without sockets or a local-network entitlement.
@MainActor
protocol JSONWebSocketChannel: AnyObject {
    func resume()
    func cancel(with code: URLSessionWebSocketTask.CloseCode, reason: Data?)
    func receive() async throws -> URLSessionWebSocketTask.Message
    func send(_ message: URLSessionWebSocketTask.Message, completionHandler: @escaping @Sendable (Error?) -> Void)
    func sendPing(pongReceiveHandler: @escaping @Sendable (Error?) -> Void)
}

@MainActor
final class URLSessionJSONWebSocketChannel: JSONWebSocketChannel {
    private let task: URLSessionWebSocketTask
    init(task: URLSessionWebSocketTask, atMost limit: Int = TVMessageLimit.message) {
        task.maximumMessageSize = limit
        self.task = task
    }
    func resume() { task.resume() }
    func cancel(with code: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        task.cancel(with: code, reason: reason)
    }
    func receive() async throws -> URLSessionWebSocketTask.Message { try await task.receive() }
    func send(_ message: URLSessionWebSocketTask.Message, completionHandler: @escaping @Sendable (Error?) -> Void) {
        task.send(message, completionHandler: completionHandler)
    }
    func sendPing(pongReceiveHandler: @escaping @Sendable (Error?) -> Void) {
        task.sendPing(pongReceiveHandler: pongReceiveHandler)
    }
}

@MainActor
final class JSONWebSocketTransport {
    typealias CloseHandler = @MainActor (Error?) -> Void
    typealias EventHandler = @MainActor (Data) -> Void

    var onUnexpectedClose: CloseHandler?
    var onEvent: EventHandler? {
        didSet {
            if let handler = onEvent {
                let buffered = bufferedEvents
                bufferedEvents.removeAll()
                for event in buffered {
                    guard !invalidated, onEvent != nil else { break }
                    handler(event)
                }
            }
        }
    }

    private let session: URLSession?
    private let channel: any JSONWebSocketChannel

    private var webSocketTask: (any JSONWebSocketChannel)?
    private var readerTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var intentionallyClosed = false
    private var invalidated = false

    private struct PendingRequest {
        let token: UUID
        let continuation: CheckedContinuation<Data, Error>
        let timeoutTask: Task<Void, Never>
        var sendTask: Task<Void, Never>?
    }

    private var activeWrites: [UUID: AdapterCallbackGate<Void>] = [:]
    private var pendingRequests: [String: PendingRequest] = [:]
    private var retiredRequestIDs: [String] = []

    private var bufferedEvents: [Data] = []
    private var eventContinuation: CheckedContinuation<Data, Error>?
    private var eventToken: UUID?
    private var eventTimeoutTask: Task<Void, Never>?

    init(
        url: URL,
        configuration: URLSessionConfiguration,
        delegate: URLSessionDelegate? = nil
    ) {
        let session = URLSession(
            configuration: configuration,
            delegate: delegate,
            delegateQueue: nil
        )
        self.session = session
        self.channel = URLSessionJSONWebSocketChannel(task: session.webSocketTask(with: url))
    }

    init(channel: any JSONWebSocketChannel) {
        self.session = nil
        self.channel = channel
    }

    var isOpen: Bool { webSocketTask != nil }

    func start() {
        guard webSocketTask == nil,
              !invalidated else {
            return
        }

        intentionallyClosed = false

        let task = channel
        webSocketTask = task
        task.resume()

        readerTask = Task { @MainActor [weak self] in
            await self?.readLoop()
        }

        pingTask = Task { @MainActor [weak self] in
            await self?.pingLoop()
        }
    }

    func disconnect() {
        intentionallyClosed = true
        invalidated = true

        readerTask?.cancel()
        readerTask = nil

        pingTask?.cancel()
        pingTask = nil

        webSocketTask?.cancel(
            with: .normalClosure,
            reason: nil
        )
        webSocketTask = nil

        session?.invalidateAndCancel()

        failAllWrites(with: CancellationError())
        failAllPending(with: CancellationError())
        failEventWaiter(with: CancellationError())
        bufferedEvents.removeAll()
        retiredRequestIDs.removeAll()
    }

    func sendJSONObject(
        _ object: [String: Any],
        timeout: TimeInterval? = nil
    ) async throws {
        try Task.checkCancellation()
        guard let webSocketTask else {
            throw TVControlError.unreachable
        }

        let data = try JSONSerialization.data(
            withJSONObject: object
        )

        guard let string = String(
            data: data,
            encoding: .utf8
        ) else {
            throw TVControlError.invalidResponse
        }

        let writeID = UUID()
        let gate = AdapterCallbackGate<Void>()
        activeWrites[writeID] = gate
        defer { activeWrites.removeValue(forKey: writeID) }
        do {
            try await gate.wait {
                gate.fail(after: Self.validTimeout(timeout ?? 3), with: TVControlError.unreachable)
                webSocketTask.send(.string(string)) { error in
                    if let error { gate.fail(error) } else { gate.succeed(()) }
                }
            }
            try Task.checkCancellation()
            guard self.webSocketTask === webSocketTask else { throw CancellationError() }
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            if self.webSocketTask === webSocketTask { handleUnexpectedClose(error) }
            throw TVControlError.unreachable
        }
    }

    func requestJSONObject(
        _ object: [String: Any],
        id: String,
        timeout: TimeInterval = 8
    ) async throws -> Data {
        try Task.checkCancellation()
        guard webSocketTask != nil else {
            throw TVControlError.unreachable
        }

        guard pendingRequests[id] == nil, !retiredRequestIDs.contains(id) else {
            throw TVControlError.invalidResponse
        }

        let token = UUID()
        let result: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Data, Error>) in

                let timeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(
                        nanoseconds: Self.nanoseconds(
                            for: timeout
                        )
                    )

                    guard !Task.isCancelled else {
                        return
                    }

                    self?.failPendingRequest(
                        id: id,
                        token: token,
                        error: TVControlError.unreachable
                    )
                }

                pendingRequests[id] = PendingRequest(
                    token: token,
                    continuation: continuation,
                    timeoutTask: timeoutTask,
                    sendTask: nil
                )

                if Task.isCancelled {
                    failPendingRequest(id: id, token: token, error: CancellationError())
                    return
                }

                let sendTask = Task { @MainActor [weak self] in
                    guard let self, self.pendingRequests[id]?.token == token else { return }

                    do {
                        try await self.sendJSONObject(
                            object, timeout: min(Self.validTimeout(timeout), 3)
                        )
                        if self.pendingRequests[id]?.token == token {
                            self.pendingRequests[id]?.sendTask = nil
                        }
                    } catch {
                        self.failPendingRequest(
                            id: id,
                            token: token,
                            error: error
                        )
                    }
                }
                pendingRequests[id]?.sendTask = sendTask
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.failPendingRequest(
                    id: id,
                    token: token,
                    error: CancellationError()
                )
            }
        }
        try Task.checkCancellation()
        guard webSocketTask != nil else { throw CancellationError() }
        return result
    }

    func nextEvent(
        timeout: TimeInterval = 60
    ) async throws -> Data {
        try Task.checkCancellation()
        guard webSocketTask != nil else { throw TVControlError.unreachable }
        if !bufferedEvents.isEmpty {
            return bufferedEvents.removeFirst()
        }

        guard eventContinuation == nil else {
            throw TVControlError.invalidResponse
        }

        let token = UUID()
        let result: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Data, Error>) in

                eventContinuation = continuation
                eventToken = token
                if Task.isCancelled {
                    failEventWaiter(with: CancellationError(), token: token)
                    return
                }

                eventTimeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(
                        nanoseconds: Self.nanoseconds(
                            for: timeout
                        )
                    )

                    guard !Task.isCancelled else {
                        return
                    }

                    self?.failEventWaiter(
                        with: TVControlError.unreachable,
                        token: token
                    )
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.failEventWaiter(
                    with: CancellationError(),
                    token: token
                )
            }
        }
        try Task.checkCancellation()
        guard webSocketTask != nil else { throw CancellationError() }
        return result
    }

    private func readLoop() async {
        guard let webSocketTask else { return }

        while !Task.isCancelled {
            do {
                let message = try await webSocketTask.receive()
                guard !Task.isCancelled, self.webSocketTask === webSocketTask else { return }
                let data = try Self.data(from: message)
                guard data.count <= TVMessageLimit.message else { throw TVControlError.invalidResponse }
                route(data)
            } catch {
                // Only Orbit's own cancellation is quiet. Any other ending
                // leaves nobody reading, so the connection has to close.
                guard !Task.isCancelled else { return }
                handleUnexpectedClose(error)
                return
            }
        }
    }

    private func route(_ data: Data) {
        if let id = Self.messageID(from: data) {
            if let pending = pendingRequests.removeValue(
                forKey: id
            ) {
                pending.timeoutTask.cancel()
                pending.sendTask?.cancel()
                retireRequestID(id)
                pending.continuation.resume(
                    returning: data
                )
                return
            }

            if retiredRequestIDs.contains(id) { return }
        }

        if let eventContinuation {
            self.eventContinuation = nil
            eventToken = nil
            eventTimeoutTask?.cancel()
            eventTimeoutTask = nil

            eventContinuation.resume(
                returning: data
            )
            return
        }

        if let onEvent {
            onEvent(data)
            return
        }

        bufferedEvents.append(data)

        if bufferedEvents.count > 32 {
            bufferedEvents.removeFirst(
                bufferedEvents.count - 32
            )
        }
        while bufferedEvents.reduce(0, { $0 + $1.count }) > TVMessageLimit.waiting {
            bufferedEvents.removeFirst()
        }
    }

    private func handleUnexpectedClose(
        _ error: Error
    ) {
        guard !intentionallyClosed else {
            return
        }

        intentionallyClosed = true
        invalidated = true
        readerTask?.cancel()
        readerTask = nil

        pingTask?.cancel()
        pingTask = nil

        let closingTask = webSocketTask
        webSocketTask = nil
        closingTask?.cancel(
            with: .goingAway,
            reason: nil
        )

        failAllWrites(with: TVControlError.unreachable)
        failAllPending(
            with: TVControlError.unreachable
        )
        failEventWaiter(
            with: TVControlError.unreachable
        )

        bufferedEvents.removeAll()
        session?.invalidateAndCancel()
        onUnexpectedClose?(error)
    }

    private func failPendingRequest(
        id: String,
        token: UUID,
        error: Error
    ) {
        guard pendingRequests[id]?.token == token,
              let pending = pendingRequests.removeValue(
            forKey: id
        ) else {
            return
        }

        pending.timeoutTask.cancel()
        pending.sendTask?.cancel()
        retireRequestID(id)
        pending.continuation.resume(
            throwing: error
        )
        // If the timeout raced a still-running write, don't leave a possibly
        // queued frame on an otherwise "healthy" session.
        if pending.sendTask != nil, !(error is CancellationError), webSocketTask != nil {
            handleUnexpectedClose(error)
        }
    }

    private func failAllWrites(with error: Error) {
        let writes = Array(activeWrites.values)
        activeWrites.removeAll()
        for gate in writes { gate.fail(error) }
    }

    private func failAllPending(
        with error: Error
    ) {
        let requests = pendingRequests
        pendingRequests.removeAll()

        for pending in requests.values {
            pending.timeoutTask.cancel()
            pending.sendTask?.cancel()
            pending.continuation.resume(
                throwing: error
            )
        }
    }

    private func failEventWaiter(
        with error: Error,
        token: UUID? = nil
    ) {
        guard token == nil || token == eventToken,
              let eventContinuation else {
            return
        }

        self.eventContinuation = nil
        eventToken = nil
        eventTimeoutTask?.cancel()
        eventTimeoutTask = nil

        eventContinuation.resume(
            throwing: error
        )
    }

    private func pingLoop() async {
        while !Task.isCancelled {
            do {
                try await Task.sleep(
                    nanoseconds: 25_000_000_000
                )

                guard !Task.isCancelled else {
                    return
                }

                try await sendPing()
            } catch is CancellationError {
                return
            } catch {
                handleUnexpectedClose(error)
                return
            }
        }
    }

    private func sendPing() async throws {
        guard let webSocketTask else {
            throw TVControlError.unreachable
        }

        let gate = AdapterCallbackGate<Void>()
        try await gate.wait {
            gate.fail(after: 10, with: TVControlError.unreachable)
            webSocketTask.sendPing { error in
                if let error { gate.fail(error) } else { gate.succeed(()) }
            }
        }
    }

    private func retireRequestID(
        _ id: String
    ) {
        guard !retiredRequestIDs.contains(
            id
        ) else {
            return
        }

        retiredRequestIDs.append(id)

        if retiredRequestIDs.count > 64 {
            retiredRequestIDs.removeFirst(
                retiredRequestIDs.count - 64
            )
        }
    }

    private static func data(
        from message: URLSessionWebSocketTask.Message
    ) throws -> Data {
        switch message {
        case .string(let string):
            guard let data = string.data(
                using: .utf8
            ) else {
                throw TVControlError.invalidResponse
            }
            return data

        case .data(let data):
            return data

        @unknown default:
            throw TVControlError.invalidResponse
        }
    }

    private static func messageID(
        from data: Data
    ) -> String? {
        guard let object = try? JSONSerialization.jsonObject(
            with: data
        ) as? [String: Any] else {
            return nil
        }

        return object["id"] as? String
    }

    private static func validTimeout(_ timeout: TimeInterval) -> TimeInterval {
        guard timeout.isFinite else { return 3 }
        return min(max(timeout, 0.001), 120)
    }

    private static func nanoseconds(
        for timeout: TimeInterval
    ) -> UInt64 {
        UInt64(
            validTimeout(timeout) * 1_000_000_000
        )
    }
}
