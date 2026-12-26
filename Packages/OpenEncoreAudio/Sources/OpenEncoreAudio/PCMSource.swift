import AVFoundation
import AudioToolbox

public enum AudioSourceError: LocalizedError {
    case unsupported(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .unsupported: "This audio format can't be played on this device."
        }
    }
}

/// Decoded audio in the engine's one working format.
public protocol PCMSource: AnyObject {
    /// Exact or estimated length in frames, if known.
    var frameCount: Int64? { get }
    /// Reads up to `frames`; returns 0 at the end.
    func read(_ frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) throws -> Int
    func seek(to frame: Int64) throws
    /// Unblocks a pending read from any thread. The source is unusable after.
    func cancel()
}

public enum WorkingFormat {
    public static let sampleRate = 44_100.0
    public static let audio = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
}

/// Decodes any format Core Audio supports, from a file.
public final class DecodedSource: PCMSource {
    private var ext: ExtAudioFileRef?
    private var rateRatio = 1.0
    public private(set) var frameCount: Int64?

    public init(url: URL) throws {
        try check(ExtAudioFileOpenURL(url as CFURL, &ext))
        try configure()
    }

    deinit {
        if let ext { ExtAudioFileDispose(ext) }
    }

    private func check(_ status: OSStatus) throws {
        guard status == noErr else { throw AudioSourceError.unsupported(status) }
    }

    private func configure() throws {
        guard let ext else { throw AudioSourceError.unsupported(0) }
        var native = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: native))
        try check(ExtAudioFileGetProperty(ext, kExtAudioFileProperty_FileDataFormat, &size, &native))
        var client = WorkingFormat.audio.streamDescription.pointee
        try check(ExtAudioFileSetProperty(ext, kExtAudioFileProperty_ClientDataFormat, UInt32(MemoryLayout.size(ofValue: client)), &client))
        if native.mChannelsPerFrame > 2 {
            var converter: AudioConverterRef?
            size = UInt32(MemoryLayout<AudioConverterRef?>.size)
            if ExtAudioFileGetProperty(ext, kExtAudioFileProperty_AudioConverter, &size, &converter) == noErr, let converter {
                var on: UInt32 = 1
                AudioConverterSetProperty(converter, kAudioConverterPropertyPerformDownmix, 4, &on)
                // A null configuration tells the file to pick up the converter's change.
                var config: UnsafeRawPointer?
                ExtAudioFileSetProperty(ext, kExtAudioFileProperty_ConverterConfig, UInt32(MemoryLayout<UnsafeRawPointer?>.size), &config)
            }
        }
        rateRatio = native.mSampleRate / WorkingFormat.sampleRate
        var frames: Int64 = 0
        size = 8
        if ExtAudioFileGetProperty(ext, kExtAudioFileProperty_FileLengthFrames, &size, &frames) == noErr, frames > 0 {
            frameCount = Int64(Double(frames) / rateRatio)
        }
    }

    public func read(_ frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) throws -> Int {
        guard let ext else { return 0 }
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(list.unsafeMutablePointer) }
        let bytes = UInt32(frames * MemoryLayout<Float>.size)
        list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes, mData: left)
        list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes, mData: right)
        var count = UInt32(frames)
        let status = ExtAudioFileRead(ext, &count, list.unsafeMutablePointer)
        // A damaged tail ends the track; it shouldn't stop the queue.
        return status == noErr ? Int(count) : 0
    }

    public func seek(to frame: Int64) throws {
        guard let ext else { return }
        try check(ExtAudioFileSeek(ext, Int64(Double(max(frame, 0)) * rateRatio)))
    }

    /// A read from a local file is over before it could be interrupted.
    public func cancel() {}
}
