#!/usr/bin/env bash
# Build Mac-side Snapdragon-Hackintosh components on an Apple Silicon Mac.
# Adapted from the commands documented in docs/zh-CN/install.md and tools/*/*on-mac*.sh.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1
export PATH="/opt/homebrew/bin:/opt/homebrew/sbin:$HOME/.cargo/bin:$PATH"
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1
STATUS=0
mark() { local rc="${2:-1}"; echo "=== RESULT [$1] exit=$rc ==="; if [ "$rc" -ne 0 ]; then STATUS=1; fi; }
mkdir -p build
if [ ! -d tools/stage1-kc ]; then echo "FATAL: Snapdragon-Hackintosh source tree is missing under $ROOT"; exit 2; fi

echo "=== ENVIRONMENT ==="
sw_vers
uname -a
xcodebuild -version || true
xcrun --show-sdk-version || true
xcode-select -p || true
df -h / || true
sysctl -n kern.hv_vmm_present kern.hv_support hw.model hw.memsize hw.ncpu || true
for t in brew meson ninja bison rustup cargo rustc clang++; do printf '%s: ' "$t"; command -v "$t" || echo none; done
brew --version 2>/dev/null | head -1 || true
brew list --versions python meson ninja bison llvm@22 rustup 2>/dev/null || true

echo "=== [1/9] x1e-absentd ==="
bash tools/stage4-absentd/build.sh
mark absentd $?

echo "=== [2/9] x1e-bluetool ==="
bash tools/stage5-bt/build-bluetool-macos.sh
mark bluetool $?

echo "=== [3/9] x1e-dp0d ==="
mkdir -p build/stage1-kc/native-display
clang -O2 -Wall -Wextra -arch arm64 -o build/stage1-kc/native-display/x1e-dp0d tools/stage1-kc/native-display/x1e-dp0d.c
rc=$?; if [ "$rc" -eq 0 ]; then codesign --force --sign - build/stage1-kc/native-display/x1e-dp0d || true; fi
mark dp0d "$rc"

echo "=== [4/9] x1e-battery-set ==="
mkdir -p build/macos
clang -O2 -arch arm64 -framework IOKit -framework CoreFoundation -o build/macos/x1e-battery-set tools/macos/x1e-battery-set.c
rc=$?; if [ "$rc" -eq 0 ]; then codesign --force --sign - build/macos/x1e-battery-set || true; fi
mark battery_set "$rc"

echo "=== [5/9] X1EAudio.driver (audio HAL) ==="
A=build/stage5-audio
rm -rf "$A"; mkdir -p "$A/X1EAudio.driver/Contents/MacOS" "$A/hal"
cp tools/stage1-kc/native-audio/X1EAudioAbi.h "$A/"
cp tools/stage1-kc/native-audio/hal/X1EAudioPlugIn.c tools/stage1-kc/native-audio/hal/Info.plist "$A/hal/"
cp "$A/hal/Info.plist" "$A/X1EAudio.driver/Contents/Info.plist"
(
  cd "$A" || exit 1
  clang -O2 -Wall -Wextra -Werror -bundle -arch arm64e -arch arm64 -mmacosx-version-min=14.0 \
    -framework CoreAudio -framework CoreFoundation -framework IOKit \
    hal/X1EAudioPlugIn.c -o X1EAudio.driver/Contents/MacOS/X1EAudio || exit 1
  codesign --force --sign - --timestamp=none X1EAudio.driver || exit 1
  file X1EAudio.driver/Contents/MacOS/X1EAudio
  codesign -dvvv X1EAudio.driver 2>&1 | head -n 6 || true
)
mark audio_hal $?

echo "=== [6/9] x1e-vt-encoderd (video daemon) ==="
V=/tmp/x1e-vt-encoderd-build
rm -rf "$V"; mkdir -p "$V/daemon" build/stage5-video
cp tools/stage1-kc/native-video/X1EVideoParavirtAbi.h "$V/"
cp tools/stage1-kc/native-video/daemon/HevcMultiTileDpbRewriter.h \
   tools/stage1-kc/native-video/daemon/X1EEmitWindow.h \
   tools/stage1-kc/native-video/daemon/X1EVpu33Limits.h \
   tools/stage1-kc/native-video/daemon/X1EVtDecoder.h \
   tools/stage1-kc/native-video/daemon/x1e_vt_encoderd.mm "$V/daemon/"
(
  cd "$V" || exit 1
  COMMON_FLAGS="-std=c++20 -fobjc-arc -O2 -Wall -Wextra -Wno-deprecated-declarations -I. -Idaemon -framework Foundation -framework IOKit -framework CoreMedia -framework CoreVideo -framework VideoToolbox"
  clang++ -arch arm64 $COMMON_FLAGS daemon/x1e_vt_encoderd.mm -o x1e-vt-encoderd.arm64 || exit 1
  clang++ -arch arm64e $COMMON_FLAGS daemon/x1e_vt_encoderd.mm -o x1e-vt-encoderd.arm64e || exit 1
  lipo -create x1e-vt-encoderd.arm64 x1e-vt-encoderd.arm64e -output x1e-vt-encoderd || exit 1
  codesign --force --sign - x1e-vt-encoderd || exit 1
  file x1e-vt-encoderd
  ls -lh x1e-vt-encoderd
)
rc=$?
if [ "$rc" -eq 0 ]; then cp "$V/x1e-vt-encoderd" build/stage5-video/x1e-vt-encoderd && chmod +x build/stage5-video/x1e-vt-encoderd; else rc=1; fi
mark video_daemon "$rc"

echo "=== [7/9] camera user tools (native macOS SDK) ==="
C=build/stage5-camera
mkdir -p "$C/X1E Camera.app/Contents/MacOS"
clang -O2 -Wall -Wextra -Werror -I tools/stage5-camera -o "$C/x1e-camsnap" tools/stage5-camera/x1e-camsnap.c
rc1=$?
clang -O2 -Wall -Wextra -Werror -fobjc-arc -Wno-deprecated-declarations -I tools/stage5-camera \
  -framework AppKit -framework QuartzCore -framework ImageIO -framework CoreGraphics \
  -o "$C/X1E Camera.app/Contents/MacOS/X1ECamera" tools/stage5-camera/X1ECameraViewer.m
rc2=$?
cat > "$C/X1E Camera.app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.x1e.camera.viewer</string>
  <key>CFBundleName</key><string>X1E Camera</string>
  <key>CFBundleDisplayName</key><string>X1E Camera</string>
  <key>CFBundleExecutable</key><string>X1ECamera</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
codesign --force --sign - "$C/x1e-camsnap" 2>/dev/null || true
codesign --force --sign - "$C/X1E Camera.app" 2>/dev/null || true
if [ "$rc1" -eq 0 ] && [ "$rc2" -eq 0 ]; then mark camera_tools 0; else mark camera_tools 1; fi

echo "=== [8/9] Installing/preparing Metal bundle build dependencies ==="
if [ ! -x /opt/homebrew/bin/python3 ]; then brew install python; fi
if ! command -v meson >/dev/null 2>&1; then brew install meson; fi
if ! command -v ninja >/dev/null 2>&1; then brew install ninja; fi
if [ ! -x /opt/homebrew/opt/bison/bin/bison ]; then brew install bison; fi
if [ ! -x /opt/homebrew/opt/llvm@22/bin/llvm-objcopy ] && [ ! -x /opt/homebrew/opt/llvm/bin/llvm-objcopy ]; then brew install llvm@22 || brew install llvm; fi
if [ ! -x "$HOME/.cargo/bin/rustup" ] && ! command -v rustup >/dev/null 2>&1; then
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain nightly --component rust-src
fi
export PATH="/opt/homebrew/opt/bison/bin:/opt/homebrew/opt/llvm@22/bin:/opt/homebrew/opt/llvm/bin:/opt/homebrew/bin:$HOME/.cargo/bin:$PATH"
if command -v rustup >/dev/null 2>&1; then
  rustup toolchain install nightly --profile minimal --component rust-src
  rustup component add rust-src --toolchain nightly || true
fi
echo "--- dependency check ---"
for t in python3 meson ninja bison rustup cargo rustc llvm-objcopy; do printf '%s: ' "$t"; command -v "$t" || echo none; done
rustup toolchain list 2>/dev/null || true
ls -d /opt/homebrew/opt/llvm*/bin/llvm-objcopy 2>/dev/null || true
mark metal_deps 0

echo "=== [9/9] NativeAdrenoMetalV2.bundle ==="
WORK="$HOME/x1e-native-metal"
rm -rf "$WORK"
mkdir -p "$WORK/patches"
cp tools/stage4-native-metal/patches/NativeMetal-x1e-v59.patch \
   tools/stage4-native-metal/patches/NativeMetal-x1e-compat.patch \
   tools/stage4-native-metal/patches/mesa-85fda3b-x1e-ir3.patch \
   tools/stage4-native-metal/patches/mesa-85fda3b-loop-fmad.patch "$WORK/patches/"
for f in tools/stage4-native-metal/patches/NativeMetal-x1e-fix-*.patch; do [ -e "$f" ] && cp "$f" "$WORK/patches/"; done
awk '/REMOTE_EOF/{f=!f;next} f' tools/stage4-native-metal/prepare-sources-on-mac.sh > /tmp/x1e-prepare-remote.sh
FORCE=--force WORK_DIR=x1e-native-metal bash /tmp/x1e-prepare-remote.sh
mark metal_prepare $?

cp tools/stage4-native-metal/rust-pac-rewrite.py \
   tools/stage4-native-metal/prepare-rust-sources.py \
   tools/stage4-native-metal/prepare-air-sources.py \
   tools/stage4-native-metal/prepare-pm4-sources.py \
   tools/stage4-native-metal/prepare-frontend.py \
   tools/stage4-native-metal/NativeMetal-depth-frontend.patch \
   tools/stage4-native-metal/X1EAirDigest.hpp \
   tools/stage4-native-metal/X1EMetalPackCache.hpp \
   tools/stage4-native-metal/X1EAirCompilerPool.hpp \
   tools/stage4-native-metal/X1ENpuOffload.hpp \
   tools/stage4-native-metal/X1EMpsGraphNpuCompiler.hpp \
   tools/stage4-native-metal/X1EMpsGraphNpuProfile.hpp \
   tools/stage4-native-metal/X1ESurfaceFence.hpp \
   tools/stage4-native-metal/X1EThreadgroup.hpp \
   tools/stage4-native-metal/X1EMipWrite.hpp \
   tools/stage4-native-metal/X1EFreeWakeup.hpp \
   tools/stage4-native-metal/LICENSE.NativeMetal "$WORK/"
awk '/REMOTE_EOF/{f=!f;next} f' tools/stage4-native-metal/build-bundle-on-mac.sh > /tmp/x1e-bundle-remote.sh
X1E_PHOTOS_XR=0 X1E_PHOTOS_XR_TRACE=0 SKIP_RUST=0 RUST_OPT_LEVEL=3 bash /tmp/x1e-bundle-remote.sh
mark metal_bundle $?
mkdir -p build/stage4-native-metal
rm -rf build/stage4-native-metal/NativeAdrenoMetalV2.bundle
if [ -d "$WORK/build-bundle/NativeAdrenoMetalV2.bundle" ]; then
  cp -R "$WORK/build-bundle/NativeAdrenoMetalV2.bundle" build/stage4-native-metal/
  mark metal_copy 0
else
  mark metal_copy 1
fi

echo "=== SUMMARY ==="
if [ "$STATUS" -eq 0 ]; then echo "ALL_OK"; else echo "SOME_FAILED"; fi
echo "$STATUS" > build/mac-build-status.txt
echo "=== FILES ==="
find build -maxdepth 4 -type f -print 2>/dev/null | sort | head -200
ls -lah build/stage4-native-metal build/stage5-audio build/stage5-video build/stage5-bt build/stage4-absentd build/macos build/stage1-kc/native-display build/stage5-camera 2>/dev/null || true
exit "$STATUS"
