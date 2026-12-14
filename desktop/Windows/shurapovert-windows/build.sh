#!/bin/bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
native_project="$project_dir/../Shurup"
cache_dir="${SHURUP_BUILD_CACHE:-$project_dir/.build/cache}"
electron_version="45.3.3"
smoke=0

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

if [[ "$(uname -s)" != Darwin ]]; then
    fail "Для этого сценария сборки нужна macOS."
fi
if [[ "${1:-}" == --mac-smoke ]]; then
    smoke=1
    shift
    output="$project_dir/.build/Electron-smoke.app"
    native_app="${1:-}"
    [[ $# -le 1 && "$(uname -m)" == arm64 ]] || fail "Использование на Apple Silicon: ./build.sh --mac-smoke [macOS-приложение]"
else
    output="${1:-$project_dir/build/Шураповерт-Windows-x64.zip}"
    native_app="${2:-}"
    [[ $# -le 2 && "$output" == *.zip ]] || fail "Использование: ./build.sh [Windows-архив.zip] [macOS-приложение]"
fi

if [[ "$smoke" -eq 0 && -z "$native_app" ]]; then
    native_resources="$project_dir/shared-resources"
elif [[ -z "$native_app" ]]; then
    native_app="$native_project/build/Шураповерт.app"
    if [[ ! -f "$native_app/Contents/Resources/Demo-result.jpg" ]]; then
        "$native_project/build.sh" "$native_app"
    fi
fi
if [[ -n "$native_app" ]]; then
    native_resources="$native_app/Contents/Resources"
fi
for name in AppIcon.png Wordmark.png Demo.jpg Demo-result.jpg Demo-credit.txt; do
    [[ -f "$native_resources/$name" ]] || fail "Не найден ресурс $name: $native_resources"
done

mkdir -p "$cache_dir" "$(dirname -- "$output")"
output_parent="$(cd -- "$(dirname -- "$output")" && pwd -P)"
output="$output_parent/$(basename -- "$output")"
stage="$(mktemp -d "$output_parent/.shurapovert.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

checksum_matches() {
    local file="$1"
    local expected="$2"
    local value
    [[ -f "$file" ]] || return 1
    value="$(shasum -a 256 < "$file")"
    [[ "${value%% *}" == "$expected" ]]
}

fetch_verified() {
    local name="$1"
    local expected="$2"
    local url="$3"
    local api_url="${4:-}"
    local cached="$cache_dir/$name"
    local download="$stage/$name"
    if checksum_matches "$cached" "$expected"; then
        return
    fi
    printf 'Загрузка %s\n' "$name"
    if ! curl -fLsS --retry 2 "$url" -o "$download" ||
        ! checksum_matches "$download" "$expected"; then
        [[ -n "$api_url" ]] || fail "Не удалось проверить файл $name."
        curl -fLsS --retry 2 -H 'Accept: application/octet-stream' "$api_url" -o "$download"
    fi
    checksum_matches "$download" "$expected" || fail "Контрольная сумма не совпала: $name"
    mv -f "$download" "$cached"
}

fetch_release() {
    local repo="$1" version="$2" name="$3" asset_id="$4" expected="$5"
    fetch_verified "$name" "$expected" \
        "https://github.com/$repo/releases/download/v$version/$name" \
        "https://api.github.com/repos/$repo/releases/assets/$asset_id"
}

copy_app() {
    local resources="$1"
    local app="$resources/app"
    local renderer="$app/renderer"
    local assets="$renderer/assets"
    mkdir -p "$assets"
    cp "$project_dir"/{package.json,main.cjs,preload.cjs,model-pack.cjs} "$app/"
    cp -R "$project_dir/vendor" "$app/"
    cp "$project_dir"/renderer/{index.html,style.css,app.js} "$renderer/"
    cp "$native_resources/AppIcon.png" "$assets/icon.png"
    cp "$native_resources/Wordmark.png" "$assets/wordmark.png"
    cp "$native_resources/Demo.jpg" "$assets/demo.jpg"
    cp "$native_resources/Demo-result.jpg" "$assets/demo-result.jpg"
    cp "$native_resources/Demo-credit.txt" "$assets/demo-credit.txt"
    rm -f "$resources/default_app.asar"
}

brand_launcher() {
    local original="$1" target="$2"
    local tools="$stage/branding"
    local resedit="resedit-3.1.1.tgz"
    local pe_library="pe-library-2.0.3.tgz"
    local size
    fetch_verified "$resedit" 11bbe2a8b75f7f57f15eaa18af4c0bcb124c60a1b9b7672d2d4255944a4bd15e \
        "https://registry.npmjs.org/resedit/-/$resedit"
    fetch_verified "$pe_library" a0e56f1c62c6e813458923c8936e57e36f23a2075708e41c73e536448c428dd1 \
        "https://registry.npmjs.org/pe-library/-/$pe_library"
    mkdir -p "$tools"/node_modules/{resedit,pe-library}
    tar -xzf "$cache_dir/$resedit" -C "$tools/node_modules/resedit" --strip-components=1
    tar -xzf "$cache_dir/$pe_library" -C "$tools/node_modules/pe-library" --strip-components=1
    for size in 16 32 48 64 128 256; do
        sips -z "$size" "$size" "$native_resources/AppIcon.png" --out "$tools/icon-$size.png" >/dev/null
    done
    cat > "$tools/brand.cjs" <<'NODE'
const fs = require('node:fs')
const path = require('node:path')
const { Data, NtExecutable, NtExecutableResource, Resource } = require('resedit')

const [source, destination] = process.argv.slice(2)
const sizes = [16, 32, 48, 64, 128, 256]
const images = sizes.map(size => fs.readFileSync(path.join(__dirname, `icon-${size}.png`)))
const header = Buffer.alloc(6 + 16 * sizes.length)
header.writeUInt16LE(1, 2)
header.writeUInt16LE(sizes.length, 4)
let nextImageOffset = header.length

for (const [index, size] of sizes.entries()) {
  const entry = 6 + 16 * index
  header[entry] = header[entry + 1] = size % 256
  header.writeUInt16LE(1, entry + 4)
  header.writeUInt16LE(32, entry + 6)
  header.writeUInt32LE(images[index].length, entry + 8)
  header.writeUInt32LE(nextImageOffset, entry + 12)
  nextImageOffset += images[index].length
}

const icon = Data.IconFile.from(Buffer.concat([header, ...images]))
const executable = NtExecutable.from(fs.readFileSync(source))
const resources = NtExecutableResource.from(executable)
const [iconGroup] = Resource.IconGroupEntry.fromEntries(resources.entries)
const [version] = Resource.VersionInfo.fromEntries(resources.entries)
if (!iconGroup || !version || icon.icons.length !== sizes.length) throw new Error('Не найдены ресурсы значка Electron')

Resource.IconGroupEntry.replaceIconsForResource(
  resources.entries, iconGroup.id, iconGroup.lang, icon.icons.map(icon => icon.data),
)
for (const language of version.getAllLanguagesForStringValues()) {
  version.setStringValues(language, {
    FileDescription: 'Шураповерт',
    ProductName: 'Шураповерт',
    OriginalFilename: 'Шураповерт.exe',
  })
}
version.outputToResourceEntries(resources.entries)
resources.outputResource(executable)
fs.writeFileSync(destination, Buffer.from(executable.generate()))
NODE
    node "$tools/brand.cjs" "$original" "$target"
}

if [[ "$smoke" == 1 ]]; then
    electron="electron-v$electron_version-darwin-arm64.zip"
    fetch_release electron/electron "$electron_version" "$electron" 748727914 \
        25ae0ce40ee462433c1029b8fcc485949fc8a89394b62b70887d7793898edc89
    ditto -x -k "$cache_dir/$electron" "$stage"
    mv "$stage/Electron.app" "$stage/package"
    resources="$stage/package/Contents/Resources"
    copy_app "$resources"
    ditto "$native_resources/RealESRGAN" "$resources/RealESRGAN"
    xattr -cr "$stage/package"
    codesign --force --deep --sign - --timestamp=none "$stage/package"
    codesign --verify --deep "$stage/package"
    if [[ -e "$output" ]]; then
        mv "$output" "$stage/previous"
    fi
    if ! mv "$stage/package" "$output"; then
        if [[ -e "$stage/previous" ]]; then mv "$stage/previous" "$output"; fi
        fail "Не удалось заменить тестовую сборку."
    fi
    printf 'Тестовая сборка: %s\n' "$output"
    exit 0
fi

electron="electron-v$electron_version-win32-x64.zip"
fetch_release electron/electron "$electron_version" "$electron" 748614127 \
    49dd2d3875944f08de03d34595cd30093c588b9edcabb41a0ac481028a3a5a8a

package="$stage/Шураповерт для Windows"
resources="$package/resources"
engine="$resources/RealESRGAN"
unzip -q "$cache_dir/$electron" -d "$package"
brand_launcher "$package/electron.exe" "$package/Шураповерт.exe"
rm "$package/electron.exe"
mv "$package/electron_wer.dll" "$package/Шураповерт_wer.dll"
copy_app "$resources"
mkdir -p "$engine/Licenses"
"$project_dir/cpu/build-native.sh" "$engine/cpu" "${SHURUP_NATIVE_CACHE:-$cache_dir/native}"
for platform in x64 arm64; do
    SHURUP_MANAGED_PLATFORM="$platform" "$project_dir/cpu/build-managed.sh" \
        "$engine/cpu/ncnn-cpu-$platform.exe" "$cache_dir/managed"
done
for name in LICENSE-Real-ESRGAN.txt LICENSE-ncnn-vulkan-wrapper.txt LICENSE-ncnn.txt LICENSE-libwebp.txt PATENTS-libwebp.txt; do
    cp "$native_resources/RealESRGAN/Licenses/$name" "$engine/Licenses/"
done
cp "$project_dir/README.md" "$package/ПРОЧТИ.txt"

zip_file="$stage/portable.zip"
python3 -m zipfile -c "$zip_file" "$package"
unzip -tq "$zip_file" >/dev/null
mv -f "$zip_file" "$output"
printf 'Готово: %s\n' "$output"
