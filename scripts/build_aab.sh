#!/bin/bash
# Build the Flutter Android AAB entirely inside Docker.
# alpine/ is self-contained — no external dependencies needed.
#
# Usage:
#   ./scripts/build_aab.sh            # release build (default)
#   ./scripts/build_aab.sh debug      # debug build
#
# Output:
#   build/linxr-release.aab   or
#   build/linxr-debug.aab
#
# Requirements: Docker only. No Flutter, Java, or Android SDK on the host.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && (pwd -W 2>/dev/null || pwd))"
source "${SCRIPT_DIR}/_build_common.sh"

BUILD_TYPE="${1:-release}"

echo "=== Building Flutter AAB (${BUILD_TYPE}) inside Docker ==="
echo "Project : ${PROJECT_ROOT}"
echo "Output  : ${OUTPUT_DIR}/linxr-${BUILD_TYPE}.aab"
echo ""

"${CONTAINER_CMD:-docker}" run --rm \
    --platform linux/amd64 \
    -v "${PROJECT_ROOT}:/workspace:ro" \
    -v "${OUTPUT_DIR}:/out" \
    -v "${GRADLE_DIR}:/root/.gradle" \
    "${IMAGE_NAME}" \
    bash -c '
set -e
git config --global --add safe.directory /opt/flutter 2>/dev/null || true

echo "--- Step 1: Scaffold fresh Flutter project ---"
flutter create \
    --no-pub \
    --project-name linxr \
    --org com.ai2th.linxr \
    --platforms android \
    /tmp/build

echo ""
echo "--- Step 2: Apply our sources ---"
cd /tmp/build

cp -r /workspace/lib/.                                  lib/
cp    /workspace/pubspec.yaml                           pubspec.yaml
cp    /workspace/analysis_options.yaml                  . 2>/dev/null || true

mkdir -p assets
cp -r /workspace/assets/.                              assets/

cp    /workspace/android/app/build.gradle               android/app/build.gradle
[ -f /workspace/android/app/proguard-rules.pro ] && \
    cp /workspace/android/app/proguard-rules.pro        android/app/proguard-rules.pro || true
cp    /workspace/android/app/src/main/AndroidManifest.xml \
                                                        android/app/src/main/AndroidManifest.xml
cp    /workspace/android/build.gradle                   android/build.gradle
cp    /workspace/android/settings.gradle                android/settings.gradle
cp    /workspace/android/gradle.properties              android/gradle.properties

rm -rf android/app/src/main/kotlin/
cp -r /workspace/android/app/src/main/kotlin            android/app/src/main/

cp -r /workspace/android/app/src/main/res/.             android/app/src/main/res/

mkdir -p android/app/src/main/assets
cp -r /workspace/android/app/src/main/assets/.          android/app/src/main/assets/

mkdir -p android/app/src/main/jniLibs
cp -r /workspace/android/app/src/main/jniLibs/.         android/app/src/main/jniLibs/

[ -f /workspace/android/app/debug.keystore ] && \
    cp /workspace/android/app/debug.keystore android/app/debug.keystore || true

echo ""
echo "--- Step 2b: Fix Gradle wrapper to 8.11.1 ---"
sed -i "s|distributionUrl=.*|distributionUrl=https\://services.gradle.org/distributions/gradle-8.11.1-bin.zip|" \
    android/gradle/wrapper/gradle-wrapper.properties

printf "flutter.sdk=/opt/flutter\nsdk.dir=/opt/android-sdk\n" > android/local.properties

# Copy release signing config if present
if [ -f /workspace/android/key.properties ]; then
    cp /workspace/android/key.properties android/key.properties
    KEYSTORE_FILE=$(grep "^storeFile=" android/key.properties | cut -d= -f2)
    [ -n "$KEYSTORE_FILE" ] && [ -f "/workspace/android/app/$KEYSTORE_FILE" ] && \
        cp "/workspace/android/app/$KEYSTORE_FILE" "android/app/$KEYSTORE_FILE" || true
fi

echo ""
echo "--- Step 3: flutter pub get ---"
flutter pub get

echo ""
echo "--- Step 3b: Generate launcher icons ---"
dart run flutter_launcher_icons

echo ""
echo "--- Step 4: flutter build appbundle ('"${BUILD_TYPE}"') ---"
export GRADLE_OPTS="-Dorg.gradle.daemon=false -Xmx5g -Dorg.gradle.internal.http.connectionTimeout=60000 -Dorg.gradle.internal.http.socketTimeout=60000"
flutter build appbundle --'"${BUILD_TYPE}"' --no-tree-shake-icons 2>&1

echo ""
echo "--- Step 5: Copy AAB to output ---"
AAB_SRC="build/app/outputs/bundle/'"${BUILD_TYPE}"'/app-'"${BUILD_TYPE}"'.aab"
AAB_OUT="linxr-'"${BUILD_TYPE}"'.aab"
if [ -f "$AAB_SRC" ]; then
    cp "$AAB_SRC" /out/$AAB_OUT
    echo "AAB size: $(du -sh /out/$AAB_OUT | cut -f1)"
else
    echo "ERROR: AAB not found at $AAB_SRC"
    ls -la build/app/outputs/bundle/ 2>/dev/null || true
    exit 1
fi
'

echo ""
echo "Build complete: ${OUTPUT_DIR}/linxr-${BUILD_TYPE}.aab"