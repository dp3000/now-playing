import CoreAudio
import os
import simd
import Foundation

// A single playback session. Set up and tear down on a serial queue, since
// starting audio can wait for macOS to ask for permission.
final class MusicAudioTap: @unchecked Sendable {
    private static let control = DispatchQueue(label: "io.github.dp3000.nowplaying.audio")
    private var tap: AudioObjectID = 0
    private var device: AudioObjectID = 0
    private var callback: AudioDeviceIOProcID?

    struct Reading {
        var levels: BeatMeter.Levels?
        var failed = false
    }
    private let pending = OSAllocatedUnfairLock(initialState: Reading())

    func read() -> Reading {
        pending.withLock { value in
            defer { value.levels = nil }
            return value
        }
    }

    @available(macOS 14.2, *)
    func start(pid: pid_t) {
        Self.control.async { [self] in
            if !open(pid: pid) {
                close()
                pending.withLock { $0.failed = true }
            }
        }
    }

    func stop() {
        if #available(macOS 14.2, *) {
            Self.control.async { [self] in close() }
        }
    }

    @available(macOS 14.2, *)
    private func open(pid: pid_t) -> Bool {
        // Resolve Music only. Never fall back to an all-process or input-device tap.
        var pid = pid
        var process: AudioObjectID = 0
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout.size(ofValue: process))
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                          UInt32(MemoryLayout<pid_t>.size), &pid, &size, &process) == noErr,
              process != 0 else { return false }
        let description = CATapDescription(monoMixdownOfProcesses: [process])
        description.name = "Now Playing — Music"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        guard AudioHardwareCreateProcessTap(description, &tap) == noErr else { return false }

        let config: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Now Playing",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                               kAudioSubTapDriftCompensationKey: true]]
        ]
        guard AudioHardwareCreateAggregateDevice(config as CFDictionary, &device) == noErr else { return false }
        var format = AudioStreamBasicDescription()
        address.mSelector = kAudioTapPropertyFormat
        size = UInt32(MemoryLayout.size(ofValue: format))
        guard AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format) == noErr,
              format.mFormatID == kAudioFormatLinearPCM, format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mBitsPerChannel == 32, format.mChannelsPerFrame == 1,
              format.mSampleRate >= 8000 else { return false }

        let analyzer = Analyzer(sampleRate: format.mSampleRate)
        let result = AudioDeviceCreateIOProcIDWithBlock(&callback, device, nil) { [pending] _, input, _, _, _ in
            guard input.pointee.mNumberBuffers == 1 else { return }
            let buffer = input.pointee.mBuffers
            guard let data = buffer.mData, buffer.mNumberChannels == 1 else { return }
            let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self),
                                              count: Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride)
            guard let levels = analyzer.meter.consume(samples) else { return }
            // Never block Core Audio on the display. Peak-hold until the next UI frame.
            _ = pending.withLockIfAvailable { $0.levels = simd_max($0.levels ?? .zero, levels) }
        }
        guard result == noErr, let callback else { return false }
        return AudioDeviceStart(device, callback) == noErr
    }

    // Owned by one serialized Core Audio I/O callback.
    private final class Analyzer: @unchecked Sendable {
        var meter: BeatMeter
        init(sampleRate: Double) { meter = BeatMeter(sampleRate: sampleRate) }
    }

    @available(macOS 14.2, *)
    private func close() {
        if let callback {
            AudioDeviceStop(device, callback)
            AudioDeviceDestroyIOProcID(device, callback)
            self.callback = nil
        }
        if device != 0 {
            AudioHardwareDestroyAggregateDevice(device)
            device = 0
        }
        if tap != 0 {
            AudioHardwareDestroyProcessTap(tap)
            tap = 0
        }
    }
}
