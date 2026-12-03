#!/bin/bash
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
test_root="$(mktemp -d "${TMPDIR:-/tmp}/round-video-renderer.XXXXXX")"
trap 'rm -rf "$test_root"' EXIT
mkdir -p "$test_root/Test.app/Contents/MacOS" "$test_root/Test.app/Contents/Resources"
cp Resources/shaders/VideoMessage.{fsh,vsh} "$test_root/Test.app/Contents/Resources/"
xcrun clang -fobjc-arc -Wno-deprecated-declarations -mmacosx-version-min=10.13 \
    -I packages/TGVideoCameraMovie/PublicHeaders/TGVideoCameraMovie \
    -I packages/TGVideoCameraMovie/Sources \
    tools/tests/round-video-camera/renderer.m \
    packages/TGVideoCameraMovie/Sources/TGPaintShader.m \
    packages/TGVideoCameraMovie/Sources/TGVideoCameraGLRenderer.m \
    -framework AppKit -framework AVFoundation -framework CoreMedia -framework CoreVideo \
    -framework OpenGL -framework QuartzCore -o "$test_root/Test.app/Contents/MacOS/test"
"$test_root/Test.app/Contents/MacOS/test"
