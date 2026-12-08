#!/bin/bash
set -euo pipefail

project="$(cd -- "$(dirname -- "$0")" && pwd -P)"
destination="${1:-$project/shurapovert-upscaler-macos.zip}"
mkdir -p "$(dirname -- "$destination")"
destination="$(cd -- "$(dirname -- "$destination")" && pwd -P)/$(basename -- "$destination")"
temporary="$(mktemp -d -t Shurup-public-build)"
trap 'rm -rf -- "$temporary"' EXIT

package="$temporary/Шураповерт для Mac"
app="$package/Шураповерт.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Helpers"
cp "$project/Info.plist" "$contents/Info.plist"
cp -R "$project/Resources" "$contents/Resources"
cp "$project/ПРОЧТИ.txt" "$project/model-sources.md" "$package/"
cp -R "$project/Third-Party-Licenses" "$package/"
engine="$contents/Helpers/realesrgan-ncnn-vulkan"
cp -p "$project/Runtime/realesrgan-ncnn-vulkan" "$engine"
expected_engine=e8f833b98bcd2cb41b7911883b9a115c98893edbe0a5d78cde90ba029b533587
digest="$(shasum -a 256 < "$engine")"
[[ "${digest%% *}" == "$expected_engine" ]]
test -z "$(find "$contents" -type f \( -name '*.bin' -o -name '*.param' \) -print -quit)"

sdk="$(xcrun --sdk macosx --show-sdk-path)"
compile_arch() {
    local arch=$1
    xcrun --sdk macosx swiftc -O -whole-module-optimization -parse-as-library -swift-version 5 \
        -target "$arch-apple-macosx14.0" -sdk "$sdk" \
        -o "$temporary/Shurup-$arch" "$project"/Sources/*.swift
}
compile_arch arm64 > "$temporary/arm64.log" 2>&1 &
arm_job=$!
compile_arch x86_64 > "$temporary/x86_64.log" 2>&1 &
intel_job=$!
compile_status=0
wait "$arm_job" || compile_status=1
wait "$intel_job" || compile_status=1
cat "$temporary/arm64.log" "$temporary/x86_64.log"
test "$compile_status" -eq 0
executable="$contents/MacOS/Shurup"
xcrun lipo -create "$temporary/Shurup-arm64" "$temporary/Shurup-x86_64" -output "$executable"

identity="${SHURUP_APPLE_SIGNING_IDENTITY:--}"
if [[ "$identity" == "-" ]]; then
    codesign --force --sign - --options runtime --timestamp=none "$app"
else
    codesign --force --sign "$identity" --options runtime --timestamp "$engine"
    codesign --force --sign "$identity" --options runtime --timestamp "$app"
fi
codesign --verify --deep --strict --all-architectures "$app"
for binary in "$engine" "$executable"; do
    architectures="$(xcrun lipo -archs "$binary")"
    [[ "$architectures" == "arm64 x86_64" || "$architectures" == "x86_64 arm64" ]]
done

archive="$temporary/shurapovert-upscaler-macos.zip"
ditto -c -k --keepParent "$package" "$archive"
unzip -tq "$archive"
mv -f "$archive" "$destination"
shasum -a 256 "$destination"
