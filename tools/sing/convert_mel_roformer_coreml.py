from __future__ import annotations

import argparse
import ast
from collections import Counter
import hashlib
import json
import math
import platform
import shutil
import sys
import tempfile
from pathlib import Path
from typing import Any


FP32_PRESERVED_OP_TYPES = frozenset(
    {
        "clip",
        "linear",
        "mul",
        "real_div",
        "reduce_sum",
        "sigmoid",
        "softmax",
        "sqrt",
        "tanh",
    }
)
CONVERSION_PRECISION = "fp16_with_selected_fp32_operations"


def parse_model_env(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        parsed = ast.literal_eval(value.strip())
        values[key.strip()] = str(parsed)
    return values


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def validate_checkpoint(directory: Path, pinned: dict[str, str]) -> dict[str, Any]:
    config_path = directory / "config.json"
    license_path = directory / "LICENSE"
    weights_path = directory / "model.safetensors"
    expected_files = (
        (weights_path, "model_bytes", "model_sha256"),
        (config_path, "config_bytes", "config_sha256"),
        (license_path, "license_bytes", "license_sha256"),
    )
    for path, size_key, hash_key in expected_files:
        if not path.is_file():
            raise ValueError(f"Pinned checkpoint is missing {path.name}.")
        if path.stat().st_size != int(pinned[size_key]) or sha256(path) != pinned[hash_key]:
            raise ValueError(f"Pinned checkpoint {path.name} failed its byte or SHA-256 check.")

    config = json.loads(config_path.read_text(encoding="utf-8"))
    expected = {
        "checkpoint_family": "kim_vocal_2",
        "dim": 384,
        "depth": 6,
        "heads": 8,
        "dim_head": 64,
        "num_bands": 60,
        "num_stems": 1,
        "mask_estimator_depth": 2,
        "n_fft": 2048,
        "hop_length": 441,
        "sample_rate": 44100,
        "_dtype": "bfloat16",
    }
    if any(config.get(key) != value for key, value in expected.items()):
        raise ValueError(
            "Pinned checkpoint configuration does not match the supported Mel-RoFormer model."
        )
    return config


class MelRoFormerCore:
    def __new__(cls, weights: dict[str, Any], torch: Any) -> Any:
        import torch.nn as nn
        import torch.nn.functional as functional

        class Core(nn.Module):
            def __init__(self, checkpoint_weights: dict[str, Any]) -> None:
                super().__init__()
                self.names: dict[str, str] = {}
                for index, (key, tensor) in enumerate(
                    sorted(checkpoint_weights.items())
                ):
                    if key.endswith("to_out.0.weight"):
                        key = f"{key[:-len('.0.weight')]}.weight"
                    if key in self.names:
                        raise ValueError(f"Checkpoint has duplicate normalized tensor key: {key}")
                    name = f"tensor_{index}"
                    self.register_buffer(name, tensor.to(dtype=torch.float32).contiguous())
                    self.names[key] = name
                self.band_dims = tuple(
                    int(self.tensor(f"band_split.to_features.{band}.0.gamma").shape[0])
                    for band in range(60)
                )
                self.feature_count = sum(self.band_dims)

            def tensor(self, key: str) -> Any:
                return getattr(self, self.names[key])

            def linear(self, value: Any, prefix: str) -> Any:
                bias_key = f"{prefix}.bias"
                bias = self.tensor(bias_key) if bias_key in self.names else None
                return functional.linear(value, self.tensor(f"{prefix}.weight"), bias)

            def normalize(self, value: Any, gamma_key: str) -> Any:
                squared_norm = torch.sum(value * value, dim=-1, keepdim=True)
                norm = torch.sqrt(squared_norm)
                denominator = torch.clamp(norm, min=1e-12)
                scale = math.sqrt(int(self.tensor(gamma_key).shape[0]))
                return value / denominator * scale * self.tensor(gamma_key)

            def rotate(self, value: Any, frequency_key: str) -> Any:
                batch, length, heads, width = value.shape
                half_width = width // 2
                positions = torch.arange(length, dtype=value.dtype, device=value.device)
                frequencies = self.tensor(frequency_key).reshape(1, half_width)
                angles = positions.reshape(length, 1) * frequencies
                cosine = torch.stack((torch.cos(angles), torch.cos(angles)), dim=-1)
                sine = torch.stack((torch.sin(angles), torch.sin(angles)), dim=-1)
                cosine = cosine.reshape(1, length, 1, width)
                sine = sine.reshape(1, length, 1, width)
                pairs = value.reshape(batch, length, heads, half_width, 2)
                even = pairs[..., 0]
                odd = pairs[..., 1]
                rotated = torch.stack((-odd, even), dim=-1).reshape(batch, length, heads, width)
                return value * cosine + rotated * sine

            def attention(self, value: Any, prefix: str) -> Any:
                batch, length, _ = value.shape
                heads = 8
                head_width = 64
                normalized = self.normalize(value, f"{prefix}.norm.gamma")
                query = self.linear(normalized, f"{prefix}.to_q").reshape(
                    batch, length, heads, head_width
                )
                key = self.linear(normalized, f"{prefix}.to_k").reshape(
                    batch, length, heads, head_width
                )
                projected = self.linear(normalized, f"{prefix}.to_v").reshape(
                    batch, length, heads, head_width
                )
                rotary_key = f"{prefix}.rotary_embed.freqs"
                query = self.rotate(query, rotary_key).transpose(1, 2)
                key = self.rotate(key, rotary_key).transpose(1, 2)
                projected = projected.transpose(1, 2)
                scores = torch.matmul(query * (1.0 / math.sqrt(head_width)), key.transpose(-1, -2))
                probabilities = torch.softmax(scores, dim=-1)
                attended = torch.matmul(probabilities, projected)
                gates = torch.sigmoid(
                    self.linear(normalized, f"{prefix}.to_gates")
                )
                gated = attended * gates.transpose(1, 2).unsqueeze(-1)
                flattened = gated.transpose(1, 2).reshape(
                    batch, length, heads * head_width
                )
                return self.linear(flattened, f"{prefix}.to_out")

            def feed_forward(self, value: Any, prefix: str) -> Any:
                normalized = self.normalize(value, f"{prefix}.net.0.gamma")
                expanded = self.linear(normalized, f"{prefix}.net.1")
                activated = functional.gelu(expanded, approximate="none")
                return self.linear(activated, f"{prefix}.net.4")

            def transformer(self, value: Any, prefix: str) -> Any:
                attention_prefix = f"{prefix}.layers.0.0"
                feed_forward_prefix = f"{prefix}.layers.0.1"
                result = value + self.attention(value, attention_prefix)
                result = result + self.feed_forward(result, feed_forward_prefix)
                return self.normalize(result, f"{prefix}.norm.gamma")

            def forward(self, band_spectra: Any) -> Any:
                batch, frames, _ = band_spectra.shape
                bands = torch.split(band_spectra, self.band_dims, dim=-1)
                projected = [
                    self.linear(
                        self.normalize(band, f"band_split.to_features.{index}.0.gamma"),
                        f"band_split.to_features.{index}.1",
                    ).unsqueeze(2)
                    for index, band in enumerate(bands)
                ]
                features = torch.cat(projected, dim=2)
                for depth in range(6):
                    time = features.transpose(1, 2).reshape(batch * 60, frames, 384)
                    time = self.transformer(time, f"layers.{depth}.0")
                    features = time.reshape(batch, 60, frames, 384).transpose(1, 2)
                    frequency = features.reshape(batch * frames, 60, 384)
                    frequency = self.transformer(frequency, f"layers.{depth}.1")
                    features = frequency.reshape(batch, frames, 60, 384)
                masks = []
                for band in range(len(self.band_dims)):
                    prefix = f"mask_estimators.0.to_freqs.{band}.0"
                    band_features = features[:, :, band, :]
                    estimate = torch.tanh(self.linear(band_features, f"{prefix}.0"))
                    estimate = torch.tanh(self.linear(estimate, f"{prefix}.2"))
                    estimate = self.linear(estimate, f"{prefix}.4")
                    vocals, gate = torch.chunk(estimate, 2, dim=-1)
                    masks.append(vocals * torch.sigmoid(gate))
                return torch.cat(masks, dim=-1)

        return Core(weights).eval()


def numerical_check(
    model: Any, package_path: Path, feature_shape: tuple[int, ...]
) -> dict[str, Any]:
    import coremltools as ct
    import numpy as np
    import torch

    compiled = ct.models.MLModel(str(package_path), compute_units=ct.ComputeUnit.CPU_ONLY)
    generator = np.random.default_rng(20261203)
    cases = (
        ("zero", np.zeros(feature_shape, dtype=np.float32)),
        ("seeded_spectral_features", generator.normal(0.0, 0.1, feature_shape).astype(np.float32)),
    )
    maximum_absolute_error_limit = 0.01
    minimum_cosine_similarity = 0.999
    reports = []
    for name, values in cases:
        with torch.inference_mode():
            reference = model(torch.from_numpy(values)).cpu().numpy()
        converted = compiled.predict({"band_spectra": values})["vocal_masks"]
        if converted.shape != reference.shape:
            raise ValueError(
                f"Core ML output shape {list(converted.shape)} does not match reference shape "
                f"{list(reference.shape)} for {name}."
            )
        finite = bool(np.isfinite(reference).all() and np.isfinite(converted).all())
        if finite:
            reference64 = reference.astype(np.float64)
            converted64 = converted.astype(np.float64)
            difference = converted64 - reference64
            reference_norm = float(np.linalg.norm(reference64))
            converted_norm = float(np.linalg.norm(converted64))
            difference_norm = float(np.linalg.norm(difference))
            relative_l2 = difference_norm / reference_norm if reference_norm > 0 else None
            maximum_absolute = float(np.max(np.abs(difference)))
            cosine_similarity = (
                float(
                    np.sum(converted64 * reference64) / (converted_norm * reference_norm)
                )
                if reference_norm > 0 and converted_norm > 0
                else None
            )
            passed = maximum_absolute <= maximum_absolute_error_limit
            if name != "zero":
                passed = passed and cosine_similarity is not None
                passed = passed and cosine_similarity >= minimum_cosine_similarity
        else:
            reference_norm = None
            converted_norm = None
            relative_l2 = None
            maximum_absolute = None
            cosine_similarity = None
            passed = False
        reports.append(
            {
                "case": name,
                "reference_l2_norm": reference_norm,
                "converted_l2_norm": converted_norm,
                "relative_l2_error": relative_l2,
                "maximum_absolute_error": maximum_absolute,
                "cosine_similarity": cosine_similarity,
                "finite": finite,
                "comparison": (
                    "maximum_absolute"
                    if name == "zero"
                    else "maximum_absolute_and_cosine"
                ),
                "passed": passed,
            }
        )
    return {
        "checkpoint_revision": "64cbfcb004e39430e5f584552c05949440ec39ce",
        "model_input_shape": list(feature_shape),
        "model_output_shape": list(feature_shape),
        "precision": CONVERSION_PRECISION,
        "reference_precision": "fp32",
        "compute_units_for_check": "CPU_ONLY",
        "acceptance_criteria": {
            "finite_output_required": True,
            "zero": {
                "maximum_absolute_error": maximum_absolute_error_limit,
            },
            "seeded_spectral_features": {
                "maximum_absolute_error": maximum_absolute_error_limit,
                "minimum_cosine_similarity": minimum_cosine_similarity,
            },
            "relative_l2_error": "reported_with_reference_and_converted_norms",
        },
        "cases": reports,
    }


def convert(model_directory: Path, output: Path) -> dict[str, Any]:
    if sys.platform != "darwin" or platform.machine() != "arm64":
        raise SystemExit("Mel-RoFormer Core ML conversion requires an Apple Silicon Mac.")
    if output.suffix != ".mlpackage":
        raise SystemExit("The output path must end in .mlpackage.")
    if output.exists():
        raise SystemExit(f"Refusing to overwrite existing output: {output}")
    output = output.resolve()

    try:
        import coremltools as ct
        import numpy as np
        import torch
        from safetensors.torch import load_file
    except ImportError as error:
        raise SystemExit(
            "Install tools/sing/requirements-coreml.txt in a Python 3.11 environment before conversion."
        ) from error

    script_directory = Path(__file__).resolve().parent
    pinned = parse_model_env(script_directory / "model.env")
    config = validate_checkpoint(model_directory, pinned)
    weights = load_file(str(model_directory / "model.safetensors"), device="cpu")
    if len(weights) != 708:
        raise ValueError(f"Expected 708 pinned model tensors, found {len(weights)}.")
    model = MelRoFormerCore(weights, torch)
    del weights
    frames = int(config["sample_rate"]) // int(config["hop_length"]) + 1
    feature_shape = (1, frames, model.feature_count)
    example = torch.zeros(feature_shape, dtype=torch.float32)
    traced = torch.jit.trace(model, example, strict=False, check_trace=False)
    output.parent.mkdir(parents=True, exist_ok=True)
    staging = Path(
        tempfile.mkdtemp(prefix=f".{output.stem}.", suffix=".mlpackage", dir=output.parent)
    )
    precision_coverage: dict[str, Counter[str]] = {"fp16": Counter(), "fp32": Counter()}

    def select_fp16_operation(op: Any) -> bool:
        uses_float32 = False
        for inputs in op.inputs.values():
            values = inputs if isinstance(inputs, (list, tuple)) else (inputs,)
            if any(
                hasattr(value, "is_tensor_or_scalar_of")
                and value.is_tensor_or_scalar_of(dtype="fp32")
                for value in values
            ):
                uses_float32 = True
                break
        preserves_fp32 = op.op_type in FP32_PRESERVED_OP_TYPES
        if uses_float32:
            precision_coverage["fp32" if preserves_fp32 else "fp16"][op.op_type] += 1
        return not preserves_fp32

    try:
        converted = ct.convert(
            traced,
            inputs=[
                ct.TensorType(name="band_spectra", shape=feature_shape, dtype=np.float32)
            ],
            outputs=[ct.TensorType(name="vocal_masks", dtype=np.float32)],
            convert_to="mlprogram",
            compute_precision=ct.transform.FP16ComputePrecision(
                op_selector=select_fp16_operation
            ),
            minimum_deployment_target=ct.target.macOS15,
            package_dir=str(staging),
        )
        converted.author = "Cadenza contributors"
        converted.short_description = "Selective-precision Mel-Band RoFormer neural separator core"
        converted.version = pinned["model_version"]
        converted.license = "MIT"
        converted.user_defined_metadata.update(
            {
                "cadenza_checkpoint_repository": pinned["repository"],
                "cadenza_checkpoint_revision": pinned["revision"],
                "cadenza_checkpoint_precision": config["_dtype"],
                "cadenza_conversion_precision": CONVERSION_PRECISION,
                "cadenza_fp32_preserved_operation_types": ",".join(
                    sorted(FP32_PRESERVED_OP_TYPES)
                ),
                "cadenza_input": (
                    f"band_spectra Float32 {list(feature_shape)} gathered stereo complex features"
                ),
                "cadenza_output": (
                    f"vocal_masks Float32 {list(feature_shape)} per-band vocal masks"
                ),
                "cadenza_dsp_boundary": (
                    "STFT, mel-band gather, mask merge, and iSTFT are outside this model"
                ),
            }
        )
        ct.models.utils.save_spec(
            converted.get_spec(),
            str(staging / "Data" / "com.apple.CoreML" / "model.mlmodel"),
        )
        missing_preserved_ops = sorted(
            FP32_PRESERVED_OP_TYPES.difference(precision_coverage["fp32"])
        )
        if missing_preserved_ops:
            raise ValueError(
                "Core ML conversion did not expose the requested FP32 operation types: "
                f"{missing_preserved_ops}"
            )
        report = numerical_check(model, staging, feature_shape)
        package_bytes = sum(
            path.stat().st_size for path in staging.rglob("*") if path.is_file()
        )
        report["precision_coverage"] = {
            "selection": "FP16ComputePrecision op_selector",
            "fp32_preserved_operation_types": {
                name: precision_coverage["fp32"][name]
                for name in sorted(FP32_PRESERVED_OP_TYPES)
            },
            "fp32_preserved_operation_count": sum(precision_coverage["fp32"].values()),
            "fp16_selected_operation_types": dict(sorted(precision_coverage["fp16"].items())),
            "fp16_selected_operation_count": sum(precision_coverage["fp16"].values()),
            "count_scope": "eligible operations with at least one Float32 tensor input",
        }
        report["package_size_bytes"] = package_bytes
        report["package_size_mib"] = round(package_bytes / (1024 * 1024), 2)
        report["checkpoint_model_version"] = pinned["model_version"]
        if not all(case["passed"] for case in report["cases"]):
            raise ValueError(
                "Core ML selective precision numerical checks failed: "
                f"{json.dumps(report, sort_keys=True)}"
            )
        staging.rename(output)
        return report
    except BaseException:
        shutil.rmtree(staging, ignore_errors=True)
        raise


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--model-directory", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    report = convert(args.model_directory, args.output)
    print(json.dumps(report, sort_keys=True, indent=2))


if __name__ == "__main__":
    main()
