import MLX
import MLXNN

/// Container for stored RoPE frequencies from the checkpoint.
///
/// Weight key: `freqs` (shape `[dimHead/2]`)
class RotaryEmbedding: Module {
    /// Precomputed frequency bases, loaded from checkpoint.
    /// Shape: `[dimHead/2]` (e.g., `[32]` for dimHead=64).
    let freqs: MLXArray

    init(dimHead: Int) {
        self.freqs = MLXArray.zeros([dimHead / 2])
    }
}

/// Multi-head attention with Rotary Position Embeddings and per-head sigmoid gates.
///
/// Weight keys (per attention block):
/// - `norm.gamma` — Pre-attention RMSNorm
/// - `rotary_embed.freqs` — Stored RoPE frequencies
/// - `to_q.weight` — Query projection `[dimInner, dim]`
/// - `to_k.weight` — Key projection `[dimInner, dim]`
/// - `to_v.weight` — Value projection `[dimInner, dim]`
/// - `to_gates.weight/bias` — Per-head sigmoid gates `[heads, dim]`
/// - `to_out.weight` — Output projection `[dim, dimInner]`
class RoFormerAttention: Module {
    @ModuleInfo var norm: RoFormerRMSNorm
    @ModuleInfo(key: "rotary_embed") var rotaryEmbed: RotaryEmbedding
    @ModuleInfo(key: "to_q") var toQ: Linear
    @ModuleInfo(key: "to_k") var toK: Linear
    @ModuleInfo(key: "to_v") var toV: Linear
    @ModuleInfo(key: "to_gates") var toGates: Linear
    @ModuleInfo(key: "to_out") var toOut: Linear

    let numHeads: Int
    let dimHead: Int
    let scale: Float

    init(dim: Int, heads: Int, dimHead: Int) {
        self.numHeads = heads
        self.dimHead = dimHead
        self.scale = 1.0 / Float(dimHead).squareRoot()

        let dimInner = heads * dimHead

        self._norm.wrappedValue = RoFormerRMSNorm(dim: dim)
        self._rotaryEmbed.wrappedValue = RotaryEmbedding(dimHead: dimHead)
        self._toQ.wrappedValue = Linear(dim, dimInner, bias: false)
        self._toK.wrappedValue = Linear(dim, dimInner, bias: false)
        self._toV.wrappedValue = Linear(dim, dimInner, bias: false)
        self._toGates.wrappedValue = Linear(dim, heads)
        self._toOut.wrappedValue = Linear(dimInner, dim, bias: false)
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        let B = x.shape[0]
        let T = x.shape[1]
        let normed = norm(x)

        let q = toQ(normed).reshaped([B, T, numHeads, dimHead]).transposed(0, 2, 1, 3)
        let k = toK(normed).reshaped([B, T, numHeads, dimHead]).transposed(0, 2, 1, 3)
        let vT = toV(normed).reshaped([B, T, numHeads, dimHead]).transposed(0, 2, 1, 3)

        let periods = reciprocal(rotaryEmbed.freqs)
        let qT = MLXFast.RoPE(
            q, dimensions: dimHead, traditional: true, base: nil, scale: 1, offset: 0,
            freqs: periods)
        let kT = MLXFast.RoPE(
            k, dimensions: dimHead, traditional: true, base: nil, scale: 1, offset: 0,
            freqs: periods)

        // Scaled dot-product attention
        let attended = MLXFast.scaledDotProductAttention(
            queries: qT, keys: kT, values: vT, scale: scale, mask: .none
        )

        // Per-head sigmoid gates: [B, T, H] → [B, H, T, 1]
        let gates = sigmoid(toGates(normed))  // [B, T, H]
        let gatesReshaped = gates.transposed(0, 2, 1).expandedDimensions(axis: -1)  // [B, H, T, 1]
        let gated = attended * gatesReshaped

        // Transpose back and project: [B, T, H*D_h]
        let output = gated.transposed(0, 2, 1, 3).reshaped([B, T, numHeads * dimHead])
        return toOut(output)
    }
}
