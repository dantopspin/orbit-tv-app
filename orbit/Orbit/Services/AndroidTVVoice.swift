import AVFAudio
import Foundation

// Sends spoken words to an Android TV, which does the listening itself. Nothing
// goes to anyone but the TV. Only the engine: Orbit has no microphone button
// yet, never asks for the microphone, and nothing in the app starts this.
// Message layout checked against tronikos/androidtvremote2 (Apache-2.0).

/// One question to the TV, from "listening" to "done".
@MainActor
final class AndroidTVVoiceStream {
    /// The TV takes 16-bit mono sound at 8 kHz, in pieces of 8 to 20 KB.
    static let smallestPiece = 8 * 1024
    static let largestPiece = 20 * 1024
    /// About 30 seconds. A forgotten open microphone must end by itself.
    static let longest = 30 * 16_000

    private(set) var isOpen = true
    private var waiting = Data()
    private var total = 0
    private let sendPiece: (Data) -> Void
    private let end: () -> Void

    init(sendPiece: @escaping (Data) -> Void, end: @escaping () -> Void) {
        self.sendPiece = sendPiece
        self.end = end
    }

    /// Returns false once the TV takes no more.
    @discardableResult
    func send(_ sound: Data) -> Bool {
        guard isOpen else { return false }
        let room = Self.longest - total
        waiting.append(sound.prefix(room))
        total += min(sound.count, room)
        while waiting.count >= Self.smallestPiece {
            let piece = Data(waiting.prefix(Self.largestPiece))
            waiting = Data(waiting.dropFirst(piece.count))
            sendPiece(piece)
        }
        if total >= Self.longest { finish() }
        return isOpen
    }

    /// Sends what is left, filled up with silence, and lets the TV answer.
    func finish() {
        guard isOpen else { return }
        if !waiting.isEmpty {
            sendPiece(waiting + Data(count: Self.smallestPiece - waiting.count))
        }
        close()
    }

    /// Stops without sending the rest.
    func cancel() {
        guard isOpen else { return }
        close()
    }

    /// The connection is gone, so there is nobody to tell.
    func lost() {
        isOpen = false
        waiting = Data()
    }

    private func close() {
        lost()
        end()
    }
}

/// Turns the iPhone's sound format into the one the TV takes.
final class AndroidTVVoiceConverter {
    static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 8_000, channels: 1, interleaved: true)!

    private let converter: AVAudioConverter

    init?(from format: AVAudioFormat) {
        guard format.sampleRate > 0, format.channelCount > 0,
              let converter = AVAudioConverter(from: format, to: Self.format) else { return nil }
        self.converter = converter
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> Data? {
        guard buffer.format == converter.inputFormat else { return nil }
        let ratio = Self.format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: capacity) else { return nil }
        // The converter asks again until it hears that there is no more.
        nonisolated(unsafe) var next: AVAudioPCMBuffer? = buffer
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            defer { next = nil }
            state.pointee = next == nil ? .noDataNow : .haveData
            return next
        }
        guard status != .error, let samples = output.int16ChannelData else { return nil }
        return Data(bytes: samples[0], count: Int(output.frameLength) * 2)
    }
}
