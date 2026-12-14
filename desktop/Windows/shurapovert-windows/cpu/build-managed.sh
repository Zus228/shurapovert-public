#!/bin/bash
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 || "$1" != *.exe || "$(uname -s)" != Darwin ]]; then
    printf 'Usage on macOS: %s OUTPUT.exe [CACHE_DIR]\n' "$0" >&2
    exit 64
fi

source_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
managed_cache="${2:-${SHURUP_BUILD_CACHE:-$source_dir/../.build/cache}/managed}"
scratch="$source_dir/../../windows-verification/cpu-probe/compiler"
runtime_version=10.0.15
runtime_url="https://builds.dotnet.microsoft.com/dotnet/Runtime/$runtime_version"

case "$(uname -m)" in
    arm64)
        runtime="dotnet-runtime-$runtime_version-osx-arm64.tar.gz"
        runtime_sha512=185c264d9e45f14da8c0b2b49a24d3a7aea471999a83aeed7a2bf164430292aabc15d9c22d2eb44b26576a4e331ca0f6b564805eb2f6588d5a290f026b86cce0
        nearby_runtime="$scratch/dotnet.tar.gz"
        ;;
    x86_64)
        runtime="dotnet-runtime-$runtime_version-osx-x64.tar.gz"
        runtime_sha512=12b021dfda6728ab222bbe759b9b6ec55ff366ee7309a21ee62d385c9ad516118a6b1180582b072cfd60835e6a588d6d59c6da45ac9fdaaaffef8b658c292a
        nearby_runtime=""
        ;;
    *)
        printf 'Unsupported host CPU.\n' >&2
        exit 64
        ;;
esac

mkdir -p "$managed_cache" "$(dirname -- "$1")"
output_dir="$(cd -- "$(dirname -- "$1")" && pwd -P)"
output="$output_dir/$(basename -- "$1")"
if [[ -d "$output" ]]; then
    printf 'Output path is a directory: %s\n' "$output" >&2
    exit 1
fi
stage="$(mktemp -d "$output_dir/.managed.XXXXXX")"
download_stage="$(mktemp -d "$managed_cache/.download.XXXXXX")"
trap 'rm -rf "$stage" "$download_stage"' EXIT

checksum_matches() {
    local file="$1" algorithm="$2" expected="$3" actual
    [[ -f "$file" ]] || return 1
    actual="$(shasum -a "$algorithm" < "$file")"
    [[ "${actual%% *}" == "$expected" ]]
}

fetch_verified() {
    local url="$1" algorithm="$2" expected="$3" nearby="$4"
    local name="${url##*/}"
    local archive="$managed_cache/$name"
    local download="$download_stage/$name"
    if checksum_matches "$archive" "$algorithm" "$expected"; then return; fi
    if checksum_matches "$nearby" "$algorithm" "$expected"; then
        cp "$nearby" "$download"
    else
        curl -fLsS --retry 2 "$url" -o "$download"
    fi
    if ! checksum_matches "$download" "$algorithm" "$expected"; then
        printf 'Checksum verification failed for %s\n' "$name" >&2
        exit 1
    fi
    mv -f "$download" "$archive"
}

nuget_root=https://api.nuget.org/v3-flatcontainer
roslyn=microsoft.net.compilers.toolset/4.14.0/microsoft.net.compilers.toolset.4.14.0.nupkg
framework=microsoft.netframework.referenceassemblies.net48/1.0.3/microsoft.netframework.referenceassemblies.net48.1.0.3.nupkg

fetch_verified "$runtime_url/$runtime" 512 "$runtime_sha512" "$nearby_runtime"
fetch_verified "$nuget_root/$roslyn" 256 941a9cf3ea618d88d01a3dd6b1a45a06bcf07716a9f81ce4031caa3edd24a845 "$scratch/roslyn.zip"
fetch_verified "$nuget_root/$framework" 256 8a7e348538e7eb91351696911689f49e3d4f63f8bab517432bbe159b8b1104a2 "$scratch/net48.zip"

refs="build/.NETFramework/v4.8"
platform="${SHURUP_MANAGED_PLATFORM:-x64}"
case "$platform" in
    arm64) platform_flags=(/define:ARM64) ;;
    x64) platform_flags=() ;;
    *) printf 'Unsupported target CPU: %s\n' "$platform" >&2; exit 64 ;;
esac
mkdir -p "$stage/runtime"
tar -xzf "$managed_cache/$runtime" -C "$stage/runtime"
unzip -q "$managed_cache/${roslyn##*/}" 'tasks/netcore/bincore/*' -d "$stage"
unzip -q "$managed_cache/${framework##*/}" "$refs"/{mscorlib,System,System.Drawing}.dll -d "$stage"

DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_ROLL_FORWARD=LatestMajor \
    "$stage/runtime/dotnet" "$stage/tasks/netcore/bincore/csc.dll" \
    /noconfig /nologo /nostdlib+ /platform:"$platform" /target:exe /optimize+ /deterministic+ \
    ${platform_flags[@]+"${platform_flags[@]}"} \
    /reference:"$stage/$refs/mscorlib.dll" /reference:"$stage/$refs/System.dll" \
    /reference:"$stage/$refs/System.Drawing.dll" /out:"$stage/$(basename -- "$output")" \
    "$source_dir/NcnnCpu.cs"
mv -f "$stage/$(basename -- "$output")" "$output"
printf 'Built %s\n' "$output"
