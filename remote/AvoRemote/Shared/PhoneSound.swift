import AVFoundation

/// The Mac tap sends signed, interleaved 16-bit PCM. Keep a bounded
/// playback queue so a network stall never creates a long audio backlog.
final class PhoneSound {
    private enum Event: Sendable {
        case play(Data, Int, Int)
        case stop
    }
    private let events: AsyncStream<Event>.Continuation

    init() {
        let (stream, sink) = AsyncStream<Event>.makeStream(bufferingPolicy: .bufferingNewest(12))
        events = sink
        Task {
            let playback = Playback()
            for await event in stream {
                switch event {
                case .play(let data, let rate, let channels):
                    await playback.play(data, rate: rate, channels: channels)
                case .stop: await playback.stop()
                }
            }
            await playback.stop()
        }
    }

    func play(_ bytes: Data, rate: Int, channels: Int) { events.yield(.play(bytes, rate, channels)) }
    func stop() { events.yield(.stop) }
    deinit { events.finish() }
}

// Audio session activation and deactivation can block. Keep them off the UI thread.
private actor Playback {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var format: AVAudioFormat?
    private var scheduled = 0
    private var generation = 0
    init() { engine.attach(player) }

    func play(_ bytes: Data, rate: Int, channels: Int) {
        guard (1...2).contains(channels), (8000...192000).contains(rate), !bytes.isEmpty,
              bytes.count % (2 * channels) == 0 else { return }
        if format?.sampleRate != Double(rate) || format?.channelCount != UInt32(channels) || !engine.isRunning {
            stop()
            guard let f = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: UInt32(channels)) else { return }
            do {
                try AVAudioSession.sharedInstance().setCategory(.playback)
                engine.connect(player, to: engine.mainMixerNode, format: f)
                try engine.start()
                format = f
                player.play()
            } catch { return }
        }
        let frames = bytes.count / 2 / channels
        guard let format, scheduled < rate / 6,
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(frames)),
              let output = pcm.floatChannelData else { return }
        pcm.frameLength = UInt32(frames)
        bytes.withUnsafeBytes { raw in
            for i in 0..<frames {
                for c in 0..<channels {
                    let sample = raw.loadUnaligned(fromByteOffset: (i * channels + c) * 2, as: Int16.self)
                    output[c][i] = Float(sample) / 32768
                }
            }
        }
        let ticket = generation
        scheduled += frames
        player.scheduleBuffer(pcm, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { await self?.played(frames, ticket: ticket) }
        }
    }
    private func played(_ frames: Int, ticket: Int) {
        if generation == ticket { scheduled -= frames }
    }
    func stop() {
        generation += 1
        scheduled = 0
        player.stop()
        engine.stop()
        if format != nil { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        format = nil
    }
}
