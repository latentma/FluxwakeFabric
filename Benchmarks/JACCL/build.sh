#!/bin/bash
# Rebuild the optional two-rank benchmark adapter from pinned upstream sources.
set -euo pipefail
base=$(cd "$(dirname "$0")" && pwd -P)
out="$base/../../.build/jaccl"
revision=dc57a4699930bb992b7add01b652207a27971dea
mlx=https://raw.githubusercontent.com/ml-explore/mlx/$revision
json=https://raw.githubusercontent.com/nlohmann/json/v3.11.3
lib=libFabricJACCL.dylib

if [[ "$(uname -s)" != Darwin || "$(uname -m)" != arm64 ]]; then
    echo "The JACCL adapter requires an Apple silicon Mac" >&2
    exit 1
fi
sdk=$(xcrun --sdk macosx --show-sdk-path)
if [[ ! -f "$sdk/usr/include/infiniband/verbs.h" || ! -f "$sdk/usr/lib/librdma.tbd" ]]; then
    echo "Select a macOS SDK with Thunderbolt RDMA support (26.2 or later)" >&2
    exit 1
fi

mkdir -p "$out"
work=$(mktemp -d "$out/tmp.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/src/jaccl"
while read -r digest path; do
    case "$path" in
        jaccl/*) url=$mlx/mlx/distributed/jaccl/lib/$path ;;
        mlx.LICENSE) url=$mlx/LICENSE ;;
        json.hpp) url=$json/single_include/nlohmann/json.hpp ;;
        json.LICENSE.MIT) url=$json/LICENSE.MIT ;;
        *) echo "Unexpected dependency entry" >&2; exit 1 ;;
    esac
    if [[ -n "${FF_JACCL_SOURCES:-}" ]]; then
        cp "$FF_JACCL_SOURCES/$path" "$work/src/$path"
    else
        curl --proto '=https' --proto-redir '=https' --fail --location --silent --show-error \
            --retry 2 --connect-timeout 15 --max-time 90 "$url" -o "$work/src/$path"
    fi
done < "$base/sources.sha256"
(cd "$work/src" && shasum -a 256 -c "$base/sources.sha256")

# Same translation units as the standalone upstream Release library.
xcrun --sdk macosx clang++ -O3 -DNDEBUG -std=c++20 -mmacosx-version-min=26.2 \
    -DFF_JACCL_REVISION="\"$revision\"" -I"$work/src" \
    "$work"/src/jaccl/{tcp,rdma,mesh,ring,jaccl}.cpp "$base/FabricJACCL.cpp" \
    -dynamiclib -Wl,-install_name,"@rpath/$lib" '-Wl,-exported_symbol,_ff_jaccl_*' \
    -o "$work/$lib"

# Verify the ABI with a separate C caller before publishing the new dylib.
xcrun --sdk macosx clang -std=c11 -mmacosx-version-min=26.2 "$base/check.c" \
    "$work/$lib" -Wl,-rpath,@loader_path -o "$work/check"
"$work/check" "$revision"
cp "$work/src/"{mlx.LICENSE,json.LICENSE.MIT} "$out/"
mv "$work/$lib" "$out/$lib"
printf 'Built %s from ml-explore/mlx %s\n' "$out/$lib" "$revision"
