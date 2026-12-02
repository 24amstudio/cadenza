#!/bin/bash
set -euo pipefail

script_directory="$(cd -- "$(dirname -- "$0")" && pwd)"
host_root="$(cd -- "$script_directory/.." && pwd)"
project_root="$(cd -- "$host_root/../.." && pwd)"
cache_key="$(
  /usr/bin/shasum -a 256 "$host_root/Package.resolved" "$script_directory/build-metal.sh"
  /usr/bin/xcodebuild -version
  /usr/bin/xcrun metal --version | head -n 1
  /usr/bin/xcrun --sdk macosx --show-sdk-build-version
)"
cache_key="$(printf '%s' "$cache_key" | /usr/bin/shasum -a 256 | awk '{print $1}')"
if [[ "${1:-}" == "--cache-key" ]]; then
  printf '%s\n' "$cache_key"
  exit 0
fi

bundle="$project_root/.cache/host-metal/$cache_key/mlx-swift_Cmlx.bundle"
if [[ -s "$bundle/Contents/Resources/default.metallib" ]]; then
  printf '%s\n' "$bundle"
  exit 0
fi

metal_source="$host_root/.build/checkouts/mlx-swift/Source/Cmlx/mlx-generated/metal"
[[ -d "$metal_source" ]] || { printf '%s\n' 'Resolve Host packages before building MLX shaders.' >&2; exit 1; }
work="$host_root/.build/metal-resource/$cache_key"
mkdir -p "$work/package/Sources/Cmlx" "$(dirname "$bundle")"
ln -sfn "$metal_source" "$work/package/Sources/Cmlx/metal"
printf '%s\n' 'public enum ShaderResources {}' > "$work/package/Sources/Cmlx/ShaderResources.swift"
node - "$metal_source" "$work/package/Package.swift" <<'NODE'
const fs = require('node:fs');
const path = require('node:path');
const [source, manifest] = process.argv.slice(2);
function metalFiles(directory, prefix = '') {
  return fs.readdirSync(directory, { withFileTypes: true }).flatMap((entry) => {
    const relative = path.posix.join(prefix, entry.name);
    if (entry.isDirectory()) return metalFiles(path.join(directory, entry.name), relative);
    return entry.isFile() && entry.name.endsWith('.metal') ? [relative] : [];
  });
}
const files = metalFiles(source).sort();
if (files.length === 0) throw new Error('No MLX Metal shaders found.');
const resources = files.map((file) => `.process(${JSON.stringify(`metal/${file}`)})`).join(', ');
fs.writeFileSync(manifest, `// swift-tools-version: 6.2\nimport PackageDescription\nlet package = Package(name: "mlx-swift", platforms: [.macOS(.v14)], products: [.library(name: "Cmlx", targets: ["Cmlx"])], targets: [.target(name: "Cmlx", sources: ["ShaderResources.swift"], resources: [${resources}])])\n`);
NODE
(
  cd "$work/package"
  /usr/bin/xcodebuild -scheme mlx-swift -configuration Release -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$work/derived" build >&2
)
generated="$work/derived/Build/Products/Release/mlx-swift_Cmlx.bundle"
[[ -s "$generated/Contents/Resources/default.metallib" ]] || { printf '%s\n' 'MLX Metal shader bundle is missing.' >&2; exit 1; }
/usr/bin/plutil -replace CFBundleIdentifier -string mlx-swift.Cmlx.resources "$generated/Contents/Info.plist"
cp -R "$generated" "$bundle"
printf '%s\n' "$bundle"
