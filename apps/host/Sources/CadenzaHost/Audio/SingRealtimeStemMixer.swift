import AVFAudio
import Foundation
import Synchronization

final class SingRealtimeStemMixer: SingRealtimeDryCapture, @unchecked Sendable {
    private static let transitionMilliseconds = 5.0

    let format: SingAudioFormat
    let playbackDelayFrames: Int64

    private let mixState: SingMixState
    private let capacity: Int
    private let dryLeft: UnsafeMutablePointer<Atomic<Float>>
    private let dryRight: UnsafeMutablePointer<Atomic<Float>>
    private let vocalLeft: UnsafeMutablePointer<Atomic<Float>>
    private let vocalRight: UnsafeMutablePointer<Atomic<Float>>
    private let dryFrames: UnsafeMutablePointer<Atomic<Int64>>
    private let vocalFrames: UnsafeMutablePointer<Atomic<Int64>>
    private let dryWriteFrame = Atomic<Int64>(0)
    private let minimumReadFrame = Atomic<Int64>(0)
    private let silenced = Atomic<Bool>(false)
    private var nextReadFrame: Int64 = 0
    private var transitionFrames: Int
    private var wet = 0.0 as Float
    private var wetStart = 0.0 as Float
    private var wetTarget = -1.0 as Float
    private var wetProgress = 0
    private var wetTransitionLeft = 0.0 as Float
    private var wetTransitionRight = 0.0 as Float
    private var gain = 1.0 as Float
    private var gainStart = 1.0 as Float
    private var gainTarget = -1.0 as Float
    private var gainProgress = 0
    private var dryAvailability = 0.0 as Float
    private var dryAvailabilityStart = 0.0 as Float
    private var dryAvailabilityTarget = -1.0 as Float
    private var dryAvailabilityProgress = 0
    private var lastAvailableLeft = 0.0 as Float
    private var lastAvailableRight = 0.0 as Float

    init?(format: SingAudioFormat, playbackDelayMs: Int64, mixState: SingMixState) {
        guard format.channelCount == 2, format.sampleRate.isFinite,
            format.sampleRate > 0, format.sampleRate <= 192_000,
            playbackDelayMs <= 10_000
        else { return nil }
        let delay = max(0, Int64((format.sampleRate * Double(max(0, playbackDelayMs)) / 1_000).rounded()))
        let safetyFrames = max(Int(format.sampleRate * 2), 8_192)
        let requestedCapacity = Int(min(Int64(Int.max / 2), delay + Int64(safetyFrames)))
        let capacity = Self.roundedCapacity(requestedCapacity)
        guard capacity > 0 else { return nil }

        self.format = format
        playbackDelayFrames = delay
        self.mixState = mixState
        self.capacity = capacity
        transitionFrames = max(1, Int((format.sampleRate * Self.transitionMilliseconds / 1_000).rounded()))
        dryLeft = .allocate(capacity: capacity)
        dryRight = .allocate(capacity: capacity)
        vocalLeft = .allocate(capacity: capacity)
        vocalRight = .allocate(capacity: capacity)
        dryFrames = .allocate(capacity: capacity)
        vocalFrames = .allocate(capacity: capacity)
        for index in 0..<capacity {
            dryLeft.advanced(by: index).initialize(to: Atomic<Float>(0))
            dryRight.advanced(by: index).initialize(to: Atomic<Float>(0))
            vocalLeft.advanced(by: index).initialize(to: Atomic<Float>(0))
            vocalRight.advanced(by: index).initialize(to: Atomic<Float>(0))
            dryFrames.advanced(by: index).initialize(to: Atomic<Int64>(-1))
            vocalFrames.advanced(by: index).initialize(to: Atomic<Int64>(-1))
        }
    }

    deinit {
        dryLeft.deinitialize(count: capacity)
        dryRight.deinitialize(count: capacity)
        vocalLeft.deinitialize(count: capacity)
        vocalRight.deinitialize(count: capacity)
        dryFrames.deinitialize(count: capacity)
        vocalFrames.deinitialize(count: capacity)
        dryLeft.deallocate()
        dryRight.deallocate()
        vocalLeft.deallocate()
        vocalRight.deallocate()
        dryFrames.deallocate()
        vocalFrames.deallocate()
    }

    func captureDry(
        _ buffers: UnsafeMutableAudioBufferListPointer,
        frameCount: Int,
        samplePosition: Int64
    ) {
        guard frameCount > 0, frameCount <= capacity, buffers.count > 0 else { return }
        if buffers.count >= 2 {
            guard let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                let right = buffers[1].mData?.assumingMemoryBound(to: Float.self)
            else { return }
            for offset in 0..<frameCount {
                let frame = samplePosition + Int64(offset)
                let slot = Self.slot(frame, capacity: capacity)
                dryFrames[slot].store(-1, ordering: .sequentiallyConsistent)
                dryLeft[slot].store(left[offset], ordering: .sequentiallyConsistent)
                dryRight[slot].store(right[offset], ordering: .sequentiallyConsistent)
                dryFrames[slot].store(frame, ordering: .sequentiallyConsistent)
            }
        } else {
            guard buffers[0].mNumberChannels >= 2,
                let interleaved = buffers[0].mData?.assumingMemoryBound(to: Float.self)
            else { return }
            for offset in 0..<frameCount {
                let frame = samplePosition + Int64(offset)
                let slot = Self.slot(frame, capacity: capacity)
                dryFrames[slot].store(-1, ordering: .sequentiallyConsistent)
                dryLeft[slot].store(interleaved[offset * 2], ordering: .sequentiallyConsistent)
                dryRight[slot].store(interleaved[offset * 2 + 1], ordering: .sequentiallyConsistent)
                dryFrames[slot].store(frame, ordering: .sequentiallyConsistent)
            }
        }
        dryWriteFrame.store(samplePosition + Int64(frameCount), ordering: .releasing)
    }

    func enqueueStem(_ buffer: SingAudioBuffer, samplePosition: Int64) {
        guard buffer.format == format, buffer.frameCount > 0, buffer.frameCount <= capacity,
            let channels = buffer.samples.floatChannelData
        else { return }
        for offset in 0..<buffer.frameCount {
            let frame = samplePosition + Int64(offset)
            let slot = Self.slot(frame, capacity: capacity)
            vocalFrames[slot].store(-1, ordering: .sequentiallyConsistent)
            vocalLeft[slot].store(channels[0][offset], ordering: .sequentiallyConsistent)
            vocalRight[slot].store(channels[1][offset], ordering: .sequentiallyConsistent)
            vocalFrames[slot].store(frame, ordering: .sequentiallyConsistent)
        }
    }

    var appliedPlaybackDelayMs: Double {
        Double(playbackDelayFrames) * 1_000 / format.sampleRate
    }

    func silence() {
        silenced.store(true, ordering: .releasing)
    }

    func render(output: UnsafeMutablePointer<AudioBufferList>, frameCount: Int) -> OSStatus {
        let buffers = UnsafeMutableAudioBufferListPointer(output)
        guard frameCount >= 0, buffers.count > 0 else { return kAudio_ParamError }
        if buffers.count >= 2 {
            guard let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                let right = buffers[1].mData?.assumingMemoryBound(to: Float.self)
            else { return kAudio_ParamError }
            render(left: left, right: right, frameCount: frameCount)
            return noErr
        }
        guard buffers[0].mNumberChannels >= 2,
            let interleaved = buffers[0].mData?.assumingMemoryBound(to: Float.self)
        else { return kAudio_ParamError }
        render(interleaved: interleaved, frameCount: frameCount)
        return noErr
    }

    func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frameCount: Int) {
        renderSamples(frameCount: frameCount, left: left, right: right, interleaved: nil)
    }

    func render(interleaved: UnsafeMutablePointer<Float>, frameCount: Int) {
        renderSamples(frameCount: frameCount, left: nil, right: nil, interleaved: interleaved)
    }

    func flush() {
        minimumReadFrame.store(dryWriteFrame.load(ordering: .acquiring), ordering: .releasing)
    }

    private func renderSamples(
        frameCount: Int,
        left: UnsafeMutablePointer<Float>?,
        right: UnsafeMutablePointer<Float>?,
        interleaved: UnsafeMutablePointer<Float>?
    ) {
        guard frameCount > 0 else { return }
        if silenced.load(ordering: .acquiring) {
            for offset in 0..<frameCount {
                if let interleaved {
                    interleaved[offset * 2] = 0
                    interleaved[offset * 2 + 1] = 0
                } else if let left, let right {
                    left[offset] = 0
                    right[offset] = 0
                }
            }
            return
        }
        let targetGain = Float(mixState.get()) / 100
        if targetGain != gainTarget {
            gainStart = gain
            gainTarget = targetGain
            gainProgress = 0
        }
        let publishedDryFrame = dryWriteFrame.load(ordering: .acquiring)
        let minimumFrame = minimumReadFrame.load(ordering: .acquiring)
        if nextReadFrame < minimumFrame { nextReadFrame = minimumFrame }
        if publishedDryFrame - nextReadFrame > Int64(capacity) {
            nextReadFrame = max(minimumFrame, publishedDryFrame - playbackDelayFrames - 1)
            wet = 0
            wetStart = 0
            wetTarget = 0
            wetProgress = transitionFrames
            dryAvailability = 0
            dryAvailabilityStart = 0
            dryAvailabilityTarget = 0
            dryAvailabilityProgress = transitionFrames
        }

        for offset in 0..<frameCount {
            let frame = nextReadFrame
            let canRead = publishedDryFrame - frame > playbackDelayFrames
            let slot = Self.slot(frame, capacity: capacity)
            let dryFrameMatches = canRead && dryFrames[slot].load(ordering: .sequentiallyConsistent) == frame
            let capturedDryL = dryFrameMatches ? dryLeft[slot].load(ordering: .sequentiallyConsistent) : 0
            let capturedDryR = dryFrameMatches ? dryRight[slot].load(ordering: .sequentiallyConsistent) : 0
            let hasDry = dryFrameMatches && dryFrames[slot].load(ordering: .sequentiallyConsistent) == frame
            let vocalFrameMatches = hasDry && vocalFrames[slot].load(ordering: .sequentiallyConsistent) == frame
            let capturedVocalL = vocalFrameMatches ? vocalLeft[slot].load(ordering: .sequentiallyConsistent) : 0
            let capturedVocalR = vocalFrameMatches ? vocalRight[slot].load(ordering: .sequentiallyConsistent) : 0
            let hasVocal = vocalFrameMatches && vocalFrames[slot].load(ordering: .sequentiallyConsistent) == frame
            let dryL = hasDry ? capturedDryL : lastAvailableLeft
            let dryR = hasDry ? capturedDryR : lastAvailableRight
            let vocalL = hasVocal ? capturedVocalL : 0
            let vocalR = hasVocal ? capturedVocalR : 0
            let nextWetTarget = hasVocal ? 1.0 as Float : 0.0 as Float
            if nextWetTarget != wetTarget {
                wetTransitionLeft = lastAvailableLeft
                wetTransitionRight = lastAvailableRight
            }
            let gainValue = Self.nextRamp(
                target: targetGain,
                current: &gain,
                start: &gainStart,
                targetState: &gainTarget,
                progress: &gainProgress,
                transitionFrames: transitionFrames)
            let wetValue = Self.nextRamp(
                target: nextWetTarget,
                current: &wet,
                start: &wetStart,
                targetState: &wetTarget,
                progress: &wetProgress,
                transitionFrames: transitionFrames)
            let availableValue = Self.nextRamp(
                target: hasDry ? 1 : 0,
                current: &dryAvailability,
                start: &dryAvailabilityStart,
                targetState: &dryAvailabilityTarget,
                progress: &dryAvailabilityProgress,
                transitionFrames: transitionFrames)
            let processedL = dryL + wetValue * (dryL - vocalL + gainValue * vocalL - dryL)
            let processedR = dryR + wetValue * (dryR - vocalR + gainValue * vocalR - dryR)
            let dryTransitionL = dryL + wetValue * (wetTransitionLeft - dryL)
            let dryTransitionR = dryR + wetValue * (wetTransitionRight - dryR)
            let availableTargetLeft = hasVocal ? processedL : dryTransitionL
            let availableTargetRight = hasVocal ? processedR : dryTransitionR
            let renderedL = Self.clip(
                hasDry
                    ? lastAvailableLeft * (1 - availableValue) + availableTargetLeft * availableValue
                    : lastAvailableLeft * availableValue)
            let renderedR = Self.clip(
                hasDry
                    ? lastAvailableRight * (1 - availableValue) + availableTargetRight * availableValue
                    : lastAvailableRight * availableValue)
            if let interleaved {
                interleaved[offset * 2] = renderedL
                interleaved[offset * 2 + 1] = renderedR
            } else if let left, let right {
                left[offset] = renderedL
                right[offset] = renderedR
            }
            if hasDry {
                lastAvailableLeft = renderedL
                lastAvailableRight = renderedR
            }
            if canRead { nextReadFrame += 1 }
        }
    }

    private static func nextRamp(
        target: Float,
        current: inout Float,
        start: inout Float,
        targetState: inout Float,
        progress: inout Int,
        transitionFrames: Int
    ) -> Float {
        if target != targetState {
            start = current
            targetState = target
            progress = 0
        }
        guard progress < transitionFrames else {
            current = target
            return current
        }
        progress += 1
        let position = Double(progress) / Double(transitionFrames)
        let weight = Float((1 - cos(Double.pi * position)) * 0.5)
        current = start + (target - start) * weight
        return current
    }

    private static func clip(_ value: Float) -> Float {
        min(1, max(-1, value))
    }

    private static func slot(_ frame: Int64, capacity: Int) -> Int {
        Int(frame % Int64(capacity))
    }

    private static func roundedCapacity(_ value: Int) -> Int {
        guard value > 0 else { return 0 }
        var capacity = 1
        while capacity < value {
            guard capacity <= Int.max / 2 else { return 0 }
            capacity <<= 1
        }
        return capacity
    }
}
