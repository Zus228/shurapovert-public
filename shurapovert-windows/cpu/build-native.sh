#!/bin/bash
set -euo pipefail

if [[ $# -ne 2 || "$(uname -s)" != Darwin ]]; then
    printf 'Usage on macOS: %s OUTPUT_DIR CACHE_DIR\n' "$0" >&2
    exit 64
fi

source_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
mkdir -p "$1" "$2"
output_dir="$(cd -- "$1" && pwd -P)"
cache_dir="$(cd -- "$2" && pwd -P)"
ncnn="$cache_dir/ncnn-20261020"
llvm="$cache_dir/llvm/bin"
cmake="$cache_dir/cmake/cmake/data/bin/cmake"

checksum_matches() {
    local file="$1" expected="$2" actual
    [[ -f "$file" ]] || return 1
    actual="$(shasum -a 256 < "$file")"
    [[ "${actual%% *}" == "$expected" ]]
}

fetch_verified() {
    local url="$1" name="$2" expected="$3" archive download
    archive="$cache_dir/$name"
    if checksum_matches "$archive" "$expected"; then return; fi
    download="$(mktemp "$cache_dir/.download.XXXXXX")"
    if ! curl -fLsS --retry 2 "$url" -o "$download" || ! checksum_matches "$download" "$expected"; then
        rm -f "$download"
        printf 'Download verification failed for %s\n' "$name" >&2
        return 1
    fi
    mv -f "$download" "$archive"
}

fetch_verified 'https://github.com/mstorsjo/llvm-mingw/releases/download/20261104/llvm-mingw-20261104-ucrt-macos-universal.tar.xz' llvm.tar.xz \
    66cbd5178c4a71b0d473e68ede172f8eb7d15d023e67f39201d0a69e21f6bf3c
fetch_verified 'https://codeload.github.com/Tencent/ncnn/tar.gz/refs/tags/20261020' ncnn.tar.gz \
    968d8d8e65ccadc803322f8238736176e0f9c929fcf484895f58a63e6b227127
cmake_wheel='cmake-3.31.6-py3-none-macosx_10_10_universal2.whl'
fetch_verified "https://files.pythonhosted.org/packages/7f/09/516b0d709672bc430eb13278f0316acd34869269447744f5d136daeef689/$cmake_wheel" "$cmake_wheel" \
    da9d4fd9abd571fd016ddb27da0428b10277010b23bb21e3678f8b9e96e1686e

if [[ ! -x "$llvm/aarch64-w64-mingw32-clang" ]]; then
    mkdir -p "$cache_dir/llvm"
    tar -xJf "$cache_dir/llvm.tar.xz" --strip-components=1 -C "$cache_dir/llvm"
fi
if [[ ! -f "$ncnn/CMakeLists.txt" ]]; then
    tar -xzf "$cache_dir/ncnn.tar.gz" -C "$cache_dir"
fi
if [[ ! -x "$cmake" ]]; then
    mkdir -p "$cache_dir/cmake"
    ditto -x -k "$cache_dir/$cmake_wheel" "$cache_dir/cmake"
fi

# MinGW's Win32 platform header omits the pthread_once declarations
# needed by ncnn's SimpleOMP implementation.
if ! grep -q '^#include <pthread.h>$' "$ncnn/src/simpleomp.cpp"; then
    patch -d "$ncnn" -p1 <<'PATCH'
--- a/src/simpleomp.cpp
+++ b/src/simpleomp.cpp
@@ -14,6 +14,10 @@
 #include <stdint.h>
 #include <stdarg.h>
 
+#if defined(_WIN32) && defined(__MINGW32__)
+#include <pthread.h>
+#endif
+
 #if __clang__
 extern "C" typedef void (*kmpc_micro)(int32_t* gtid, int32_t* tid, ...);
 extern "C" typedef void (*kmpc_micro_0)(int32_t* gtid, int32_t* tid);
PATCH
fi

# Retain the layers used by both bundled models and their internal operators.
model_layers='binaryop concat convolution eltwise input interp split'
internal_layers='bias cast clip crop dequantize flatten gelu gemm hardsigmoid hardswish innerproduct mish packing padding prelu quantize relu requantize reshape scale sigmoid silu swish tanh'
layer_flags=()
while IFS= read -r layer; do
    case " $model_layers $internal_layers " in
        *" $layer "*) value=ON ;;
        *) value=OFF ;;
    esac
    layer_flags+=("-DWITH_LAYER_${layer}=$value")
done < <(sed -nE 's/^ncnn_add_layer\(([A-Za-z0-9]+)[^)]*\)$/\1/p' "$ncnn/src/CMakeLists.txt" | tr '[:upper:]' '[:lower:]')

build_cpu() {
    local platform="$1" processor="$2" inline_asm="$3" verified_hash="$4"
    local triple="$processor-w64-mingw32" build="$cache_dir/build-$platform"
    local cached="$cache_dir/$platform/ncnn.dll"
    if checksum_matches "$cached" "$verified_hash"; then return; fi
    local -a cpu_flags=()
    if [[ "$platform" == arm64 ]]; then
        # These two values were retained in the production ARM64 CMake cache.
        # Pin them for a clean rebuild with the same CPU dispatch paths.
        cpu_flags=(-DNCNN_ARM82DOT=ON -DNCNN_ARM82FP16FML=ON)
    fi

    "$cmake" -S "$ncnn" -B "$build" -G 'Unix Makefiles' \
        -DCMAKE_SYSTEM_NAME=Windows -DCMAKE_SYSTEM_PROCESSOR="$processor" \
        -DCMAKE_C_COMPILER="$llvm/$triple-clang" -DCMAKE_CXX_COMPILER="$llvm/$triple-clang++" \
        -DCMAKE_RC_COMPILER="$llvm/$triple-windres" \
        -DCMAKE_C_FLAGS='-g0' -DCMAKE_CXX_FLAGS='-g0' \
        -DCMAKE_SHARED_LINKER_FLAGS='-static -Wl,--no-insert-timestamp' \
        -DCMAKE_BUILD_TYPE=Release -DNCNN_VERSION=20261020 \
        -DNCNN_SHARED_LIB=ON -DNCNN_C_API=ON \
        -DNCNN_VULKAN=OFF -DNCNN_THREADS=ON -DNCNN_OPENMP=ON -DNCNN_SIMPLEOMP=ON \
        -DNCNN_BUILD_TESTS=OFF -DNCNN_BUILD_BENCHMARK=OFF -DNCNN_BUILD_EXAMPLES=OFF \
        -DNCNN_BUILD_TOOLS=OFF -DNCNN_INSTALL_SDK=OFF \
        -DNCNN_ARM82=OFF -DNCNN_ARM86SVE=OFF -DNCNN_ARM84I8MM=OFF -DNCNN_ARM84BF16=OFF \
        -DNCNN_AVX512=OFF -DNCNN_XOP=OFF -DNCNN_GNU_INLINE_ASM="$inline_asm" \
        ${cpu_flags[@]+"${cpu_flags[@]}"} "${layer_flags[@]}"
    "$cmake" --build "$build" --config Release --parallel "${SHURUP_COMPILE_JOBS:-3}"
    mkdir -p "$cache_dir/$platform"
    cp "$build/src/libncnn.dll" "$cached"
    checksum_matches "$cached" "$verified_hash" || {
        printf 'Rebuilt ncnn %s DLL does not match the production hash.\n' "$platform" >&2
        return 1
    }
}

verify_cpu() {
    local dll="$1" machine="$2" headers name exports imports
    headers="$("$llvm/llvm-readobj" --file-headers --coff-imports --coff-exports "$dll")"
    if ! grep -q "Machine: $machine " <<< "$headers"; then
        printf 'Unexpected PE architecture for %s\n' "$dll" >&2
        return 1
    fi
    imports="$(sed -nE 's/^  Name: (.+\.[dD][lL][lL])$/\1/p' <<< "$headers")"
    if [[ -z "$imports" ]] || grep -Eivq '^(KERNEL32\.dll|api-ms-win-crt-[a-z0-9-]+\.dll)$' <<< "$imports"; then
        printf 'Unexpected runtime dependencies for %s\n%s\n' "$dll" "$imports" >&2
        return 1
    fi
    exports="$(sed -nE 's/^  Name: (ncnn_[A-Za-z0-9_]+)$/\1/p' <<< "$headers")"
    while IFS= read -r name; do
        if ! grep -Fqx "$name" <<< "$exports"; then
            printf 'Missing ncnn export %s in %s\n' "$name" "$dll" >&2
            return 1
        fi
    done < <(sed -nE 's/.*static extern [A-Za-z0-9]+ (ncnn_[A-Za-z0-9_]+)\(.*/\1/p' "$source_dir/NcnnCpu.cs")
}

# ARM64 uses NEON intrinsics. Clang's ARM64 PE assembler can fail to
# evaluate unwind lengths for convolution kernels with GNU inline assembly.
build_cpu arm64 aarch64 OFF a13b7f3e04261e449f5565ef6f19c0efb9e07dffda16a52d9ff0e95ad631e663
build_cpu x64 x86_64 ON 703e9695a37da178f0d5bfbb6e2d23e6804cd5b6b8270d8a43d93dcbed91b5df
verify_cpu "$cache_dir/arm64/ncnn.dll" IMAGE_FILE_MACHINE_ARM64
verify_cpu "$cache_dir/x64/ncnn.dll" IMAGE_FILE_MACHINE_AMD64

mkdir -p "$output_dir/arm64/bin" "$output_dir/x64/bin" "$output_dir/Licenses"
install -m 644 "$cache_dir/arm64/ncnn.dll" "$output_dir/arm64/bin/ncnn.dll"
install -m 644 "$cache_dir/x64/ncnn.dll" "$output_dir/x64/bin/ncnn.dll"
install -m 644 "$ncnn/LICENSE.txt" "$output_dir/Licenses/LICENSE-ncnn-20261020.txt"
install -m 644 "$cache_dir/llvm/LICENSE.TXT" "$output_dir/Licenses/LICENSE-LLVM.txt"
mingw_licenses="$cache_dir/llvm/aarch64-w64-mingw32/share/mingw32"
install -m 644 "$mingw_licenses"/COPYING.MinGW-w64{,-runtime}.txt \
    "$mingw_licenses/COPYING.winpthreads.txt" "$output_dir/Licenses"
printf 'Staged ncnn CPU libraries in %s\n' "$output_dir"
