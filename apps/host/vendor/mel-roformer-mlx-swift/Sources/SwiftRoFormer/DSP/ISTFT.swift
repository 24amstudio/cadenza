import MLX
import MLXFFT

/// Inverse Short-Time Fourier Transform implementation.
///
/// Reconstructs a time-domain signal from a complex-valued spectrogram
/// using irfft and overlap-add synthesis.
enum ISTFT {

    /// Compute the inverse STFT to reconstruct a time-domain signal.
    ///
    /// - Parameters:
    ///   - spectrogram: Complex-valued input of shape `[batch, channels, freq_bins, frames]`.
    ///   - nFFT: FFT size (default 2048).
    ///   - hopLength: Hop size between frames (default 441).
    ///   - window: Window function array of shape `[nFFT]`.
    ///   - length: Expected output length. If nil, computed from frame count.
    /// - Returns: Real-valued signal of shape `[batch, channels, samples]`.
    static func istft(
        _ spectrogram: MLXArray,
        nFFT: Int = 2048,
        hopLength: Int = 441,
        window: MLXArray,
        length: Int? = nil
    ) -> MLXArray {
        precondition(spectrogram.ndim == 4,
                     "ISTFT input must be 4D [batch, channels, freq_bins, frames], got \(spectrogram.ndim)D")
        precondition(window.ndim == 1 && window.shape[0] == nFFT,
                     "Window must be 1D with length \(nFFT), got shape \(window.shape)")

        let shape = spectrogram.shape
        let batch = shape[0]
        let channels = shape[1]
        // freq_bins = shape[2], frames = shape[3]
        let numFrames = shape[3]

        // Transpose to [batch, channels, frames, freq_bins] for irfft
        let transposed = spectrogram.transposed(0, 1, 3, 2)

        // Reshape to [batch * channels, frames, freq_bins]
        let flat = transposed.reshaped([batch * channels, numFrames, -1])

        // Apply irfft to get real-valued frames: [batch*channels, frames, nFFT]
        let frames = MLXFFT.irfft(flat, n: nFFT, axis: -1)

        // Apply window to each frame
        let windowedFrames = frames * window  // broadcast [nFFT]

        // Overlap-add reconstruction
        let padAmount = nFFT / 2
        let expectedLength = (numFrames - 1) * hopLength + nFFT
        let outputLength = length.map { $0 + 2 * padAmount } ?? expectedLength

        let frameStarts = MLXArray((0..<numFrames).map { Int32($0 * hopLength) })
            .reshaped([numFrames, 1])
        let sampleOffsets = MLXArray((0..<nFFT).map { Int32($0) }).reshaped([1, nFFT])
        let positions = (frameStarts + sampleOffsets).reshaped([-1])

        let updates = windowedFrames.reshaped([batch * channels, -1]).transposed(1, 0)
        let summed = MLXArray.zeros([outputLength, batch * channels], dtype: .float32)
            .at[positions].add(updates)

        let windowSquared = window * window
        let windowTiles = broadcast(
            windowSquared.expandedDimensions(axis: 0),
            to: [numFrames, nFFT]
        ).reshaped([-1])
        let windowSum = MLXArray.zeros([outputLength, 1], dtype: .float32)
            .at[positions].add(windowTiles.expandedDimensions(axis: 1))

        // Normalize by window sum (avoid division by zero)
        // Use 1e-6 for float32 numerical stability (1e-8 is too close to float32 precision limit)
        let epsilon = MLXArray(Float(1e-6))
        let output = summed / maximum(windowSum, epsilon)

        // Remove center padding and trim to requested length
        let trimStart = padAmount
        let trimEnd: Int
        if let length = length {
            trimEnd = trimStart + length
        } else {
            trimEnd = outputLength - padAmount
        }

        let trimmed = output[trimStart..<trimEnd, 0...].transposed(1, 0)
        return trimmed.reshaped([batch, channels, trimEnd - trimStart])
    }
}
