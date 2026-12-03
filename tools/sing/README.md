# Sing model backends

The default Host backend is the pinned MIT-licensed MLX implementation and
the `mlx-community/mel-roformer-kim-vocal-2-mlx` checkpoint. Production Host
archives bundle the exact model snapshot after `fetch_model.sh` verifies its
weight, configuration, license, size, and SHA-256 pins. Development runs may fall back to the local Hugging Face
cache. All inference stays on Apple Silicon; the Remote never receives model
or audio data.

To prepare the verified archive resource manually on macOS:

```bash
bash tools/sing/fetch_model.sh apps/host/.build/sing-model
```

Run the native Apple Silicon inference benchmark against that verified model:

```bash
bash tools/sing/benchmark.sh apps/host/.build/sing-model 1 3
```

The command reports model load time, mean/min/max inference time, and realtime
factor for one-second stereo windows. Record its output with the release build,
alongside Activity Monitor or Instruments CPU, resident memory, dropped-buffer,
route-recovery, and end-to-end latency measurements.

The checkpoint is described at
<https://huggingface.co/mlx-community/mel-roformer-kim-vocal-2-mlx> and is
based on [Mel-Band RoFormer](https://arxiv.org/abs/2310.01809).

## Optional Core ML conversion

Host loads an optional `SingSeparator.mlmodelc` from its resources. The model
must expose this fixed Core ML interface:

- input `audio`: Float32 `[1, 2, frames]`;
- output `vocals`: Float32 `[1, 2, frames]`.

To create a package from a licensed TorchScript model on an Apple Silicon Mac:

```bash
python3 -m pip install torch numpy coremltools
python3 tools/sing/convert_waveform_model.py \
  --torchscript /path/to/your/separator.pt \
  --output apps/host/Resources/SingSeparator.mlpackage
```

Compile or add the generated package to the Host target so the application
bundle contains `SingSeparator.mlmodelc`. The source model must already be
available locally, and its weights, conversion code, and runtime license must
be reviewed before distribution. The tool does not fetch model files.

The converter assumes the supplied model already performs any STFT/ISTFT and
overlap-add work needed by its waveform interface. A MelBandRoformer backbone
that exposes spectrogram tensors needs a separate wrapper before conversion;
see [docs/SING.md](../../docs/SING.md).

## Pinned Mel-RoFormer spectral core

The pinned `mlx-community/mel-roformer-kim-vocal-2-mlx` snapshot at revision
`64cbfcb004e39430e5f584552c05949440ec39ce` is a Kim Vocal 2 Mel-Band RoFormer
checkpoint. Its configuration is 44.1 kHz with a 2048-point FFT and 441-sample
hop. It is not the TFC-TDF model or spectrogram shape described in the earlier
conversion proposal. The checkpoint metadata identifies
[`KimberleyJSN/melbandroformer`](https://huggingface.co/KimberleyJSN/melbandroformer)
as its source. The pinned checkpoint and the Swift MLX implementation are MIT
licensed; see the [model license](https://huggingface.co/mlx-community/mel-roformer-kim-vocal-2-mlx/blob/64cbfcb004e39430e5f584552c05949440ec39ce/LICENSE)
and [implementation](https://github.com/xocialize/mel-roformer-mlx-swift).

On Apple Silicon with Python 3.11 and macOS 15 or later, fetch the verified
checkpoint, install the pinned conversion tools, and build the Core ML package:

```bash
bash tools/sing/fetch_model.sh /tmp/cadenza-sing-model
python3.11 -m venv /tmp/cadenza-sing-coreml
/tmp/cadenza-sing-coreml/bin/python -m pip install -r tools/sing/requirements-coreml.txt
/tmp/cadenza-sing-coreml/bin/python tools/sing/convert_mel_roformer_coreml.py \
  --model-directory /tmp/cadenza-sing-model \
  --output /tmp/MelRoFormerCore.mlpackage
```

The converter checks the pinned weight, configuration, and license hashes
before loading the checkpoint. It tries a mixed-precision ML Program for
one-second windows: `clip`, `linear`, `mul`, `real_div`, `reduce_sum`,
`sigmoid`, `softmax`, `sqrt`, and `tanh` remain Float32, while other eligible
operations use Float16. Its input is gathered spectral data shaped
`[1, 101, 7916]`; its output is a per-band vocal mask of the same shape. The
report includes the selected operation counts and the expanded package size.

The deterministic numerical check compares CPU-only Core ML predictions with
the converter's Float32 PyTorch translation on zero and seeded synthetic
inputs. It requires finite outputs, maximum absolute error no greater than
`0.01`, and seeded-input cosine similarity of at least `0.999`; relative L2
error is reported. It verifies conversion parity for those inputs; it does not
measure separation quality or compare against a full MLX run. The check makes
no claim about ANE placement.

The 3 December 2026 CPU trial with Core ML Tools 9.0 did not pass the zero-input
maximum-error bound: the candidate measured `0.01043` against the `0.01`
limit. Seeded input passed with `0.00139` maximum error and `0.999995` cosine
similarity. The expanded candidate package measured `913,747,478` bytes
(`871.42` MiB). Because the zero-input check failed, the converter removed its
temporary package instead of writing the requested output.

The package does not include STFT, mel-band gathering, mask merging, or iSTFT,
and it does not match Host's current waveform `audio`/`vocals` Core ML interface.
It cannot be added to Host's release resources until those DSP boundaries and
the runtime interface are implemented and validated. Keep at least 2 GiB free
for conversion because Core ML Tools temporarily stores both source and
packaged weights. No Host audio files are used by the numerical check.
