import MLX
import MLXNN

/// Splits a stereo complex spectrogram into mel bands and projects to hidden dim.
///
/// **Split**: Gathers stereo-interleaved frequency bins per mel band,
/// applies per-band `Sequential(RMSNorm, Linear)` projection.
///
/// **Merge**: Scatters per-band masks back to the full spectrum using
/// `scatter_add` with overlap averaging.
///
/// Weight keys:
/// - `to_features.{0-59}.0.gamma` — per-band RMSNorm
/// - `to_features.{0-59}.1.weight/bias` — per-band Linear
///
/// Each entry in `to_features` is stored as a `[Module]` array
/// `[RoFormerRMSNorm, Linear]` matching PyTorch's `nn.Sequential(norm, linear)`
/// where indices 0 and 1 are the array positions.
class BandSplit: Module {
    @ModuleInfo(key: "to_features") var toFeatures: [[Module]]

    /// Mel filterbank data (not learnable).
    let filterbank: MelFilterbank

    /// Hidden dimension for transformer.
    let dim: Int

    init(config: RoFormerConfiguration) {
        self.dim = config.dim

        // Build mel filterbank to determine per-band dimensions
        let fb = MelFilterbank(
            sampleRate: config.sampleRate,
            nFFT: config.nFFT,
            numBands: config.numBands
        )
        self.filterbank = fb

        // Create per-band projections as [RoFormerRMSNorm, Linear] arrays
        // This matches PyTorch Sequential(norm, linear) with indices 0 and 1
        self._toFeatures.wrappedValue = fb.bandDims.map { bandDim -> [Module] in
            [
                RoFormerRMSNorm(dim: bandDim),
                Linear(bandDim, config.dim),
            ]
        }
    }

    /// Apply a per-band projection (norm → linear).
    private func projectBand(_ x: MLXArray, band: Int) -> MLXArray {
        let norm = toFeatures[band][0] as! RoFormerRMSNorm
        let linear = toFeatures[band][1] as! Linear
        return linear(norm(x))
    }

    /// Split a stereo complex spectrogram into mel bands.
    ///
    /// - Parameter stftRepr: CaC representation `[batch, freqBins*2, frames, 2]`
    ///   where the second-to-last dim is stereo-interleaved frequencies
    ///   and the last dim is real/imaginary.
    /// - Returns: Band features `[batch, frames, numBands, dim]`.
    func split(_ stftRepr: MLXArray) -> MLXArray {
        let batch = stftRepr.shape[0]
        let frames = stftRepr.shape[2]

        // Gather by stereo-interleaved frequency indices
        // stftRepr: [batch, 2050, frames, 2]
        // After gather: [batch, totalGathered, frames, 2]
        let gathered = stftRepr[0..., filterbank.freqIndices, 0..., 0...]

        // Rearrange to [batch, frames, totalGathered * 2]
        // Flatten the freq and complex dims: totalGathered entries × 2 (re/im)
        let flatGathered = gathered.transposed(0, 2, 1, 3)  // [batch, frames, totalGathered, 2]
        let flattened = flatGathered.reshaped([batch, frames, -1])  // [batch, frames, totalGathered*2]

        // Split into per-band slices and apply projections
        var bandOutputs = [MLXArray]()
        bandOutputs.reserveCapacity(toFeatures.count)
        var offset = 0
        for i in 0..<toFeatures.count {
            let bandDim = filterbank.bandDims[i]
            let bandSlice = flattened[0..., 0..., offset..<(offset + bandDim)]  // [batch, frames, bandDim]
            let projected = projectBand(bandSlice, band: i)  // [batch, frames, dim]
            bandOutputs.append(projected.expandedDimensions(axis: 2))  // [batch, frames, 1, dim]
            offset += bandDim
        }

        // Concatenate along band axis: [batch, frames, numBands, dim]
        return concatenated(bandOutputs, axis: 2)
    }

    /// Merge per-band masks back to the full stereo spectrum using scatter_add.
    ///
    /// - Parameters:
    ///   - bandMasks: Per-band mask outputs, concatenated `[batch, frames, totalBandDim]`
    ///     where totalBandDim is the sum of all bandDims.
    ///   - freqBinsTimesTwo: Total stereo frequency entries (freqBins × 2 = 2050).
    /// - Returns: Full-spectrum mask `[batch, freqBinsTimesTwo, frames, 2]`.
    func merge(bandMasks: MLXArray, freqBinsTimesTwo: Int) -> MLXArray {
        let batch = bandMasks.shape[0]
        let frames = bandMasks.shape[1]

        let contributions = bandMasks
            .reshaped([batch, frames, -1, 2])
            .transposed(2, 0, 1, 3)

        let scattered = MLXArray.zeros([freqBinsTimesTwo, batch, frames, 2])
            .at[filterbank.freqIndices].add(contributions)

        // Divide by overlap count to average overlapping bands
        // numBandsPerFreq: [2050], broadcast to [1, 2050, 1, 1]
        let divisor = clip(
            filterbank.numBandsPerFreq.reshaped([1, freqBinsTimesTwo, 1, 1]),
            min: 1.0
        )
        return scattered.transposed(1, 0, 2, 3) / divisor
    }
}
