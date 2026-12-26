#!/bin/bash
# Compiles the Rust core for iPhone and Simulator, generates its Swift
# bindings, and packs both into Packages/OpenEncoreCore. Run once after cloning
# and again whenever something under rust/ changes.
set -euo pipefail

cd "$(dirname "$0")/.."
export PATH="$HOME/.cargo/bin:$PATH"
export IPHONEOS_DEPLOYMENT_TARGET=26.0
# Error messages carry source paths; keep this Mac's folders out of them.
export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=$HOME/.cargo=cargo"$'\x1f'"--remap-path-prefix=$HOME/.rustup=rustup"$'\x1f'"--remap-path-prefix=$PWD=openencore"
# The same for the C code of the bundled SQLite.
export CC_SHELL_ESCAPED_FLAGS=1 CFLAGS="'-ffile-prefix-map=$HOME=home'"

command -v cargo >/dev/null || { echo "Rust isn't installed. See https://rustup.rs"; exit 1; }
xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1 || { echo "Xcode's iOS SDK isn't available. Run: sudo xcode-select -s /Applications/Xcode.app"; exit 1; }
if command -v rustup >/dev/null; then
    for target in aarch64-apple-ios aarch64-apple-ios-sim; do
        rustup target list --installed | grep -qx "$target" || rustup target add "$target"
    done
fi

PACKAGE=Packages/OpenEncoreCore
OUT=rust/target
GENERATED=$OUT/bindings

echo "▸ Compiling for iPhone and Simulator"
(cd rust && cargo build --release --lib -p openencore-core --target aarch64-apple-ios --target aarch64-apple-ios-sim)

echo "▸ Generating Swift bindings"
(cd rust && cargo build --lib -p openencore-core)
rm -rf "$GENERATED"
(cd rust && cargo run -q -p uniffi-bindgen -- generate target/debug/libopenencore_core.dylib --metadata-no-deps --no-format --language swift --out-dir target/bindings)

echo "▸ Packing the XCFramework"
# Drops debug information and private symbols: a quarter of the size.
for target in aarch64-apple-ios aarch64-apple-ios-sim; do
    mkdir -p "$GENERATED/$target"
    xcrun strip -S -x -o "$GENERATED/$target/libopenencore_core.a" "$OUT/$target/release/libopenencore_core.a" 2>/dev/null
done
mkdir -p "$GENERATED/headers/openencore_coreFFI" "$PACKAGE/Sources/OpenEncoreCore"
cp "$GENERATED/openencore_coreFFI.h" "$GENERATED/headers/openencore_coreFFI/"
cp "$GENERATED/openencore_coreFFI.modulemap" "$GENERATED/headers/openencore_coreFFI/module.modulemap"
rm -rf "$PACKAGE/OpenEncoreCoreFFI.xcframework"
xcodebuild -create-xcframework \
    -library "$GENERATED/aarch64-apple-ios/libopenencore_core.a" -headers "$GENERATED/headers" \
    -library "$GENERATED/aarch64-apple-ios-sim/libopenencore_core.a" -headers "$GENERATED/headers" \
    -output "$PACKAGE/OpenEncoreCoreFFI.xcframework" >/dev/null
cp "$GENERATED/openencore_core.swift" "$PACKAGE/Sources/OpenEncoreCore/OpenEncoreCore.swift"
echo "✓ $PACKAGE is ready"
