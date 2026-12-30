#!/bin/sh
# Build the Windows release zip: windows/dist/Ten4-windows-x64.zip (self-contained win-x64).
# Runs on macOS or Linux with the .NET 10 SDK. No .pdb, no local paths in the binaries, and the
# license texts for everything bundled (LICENSE, THIRD-PARTY-NOTICES.md, licenses/).
set -eu
cd "$(dirname "$0")/.."
ROOT=$(pwd)
REVISION=${TEN4_SOURCE_REVISION:-$(git rev-parse HEAD)}
case "$REVISION" in *[!a-f0-9]*|'') echo "Invalid source revision" >&2; exit 1;; esac
test "${#REVISION}" = 40
DIST=windows/dist
OUT=$DIST/Ten4
NUGET=${NUGET_PACKAGES:-$HOME/.nuget/packages}

rm -rf "$OUT" "$DIST/Ten4-windows-x64.zip"
dotnet publish windows/App/Ten4.csproj -c Release -o "$OUT" \
    -p:DebugType=none -p:DebugSymbols=false -p:Deterministic=true \
    -p:ContinuousIntegrationBuild=true -p:SourceRevisionId="$REVISION" \
    -p:PathMap="$ROOT=/src"
find "$OUT" -name '*.pdb' -delete

mkdir -p "$OUT/licenses/openvino" "$OUT/licenses/dotnet"
cp LICENSE "$OUT/LICENSE.txt"
cp THIRD-PARTY-NOTICES.md "$OUT/THIRD-PARTY-NOTICES.md"
cp windows/README.md "$OUT/README.md"
printf 'Ten4 Windows test build\nSource revision %s\n' "$REVISION" > "$OUT/SOURCE.txt"
cp windows/CHANGES.md "$OUT/CHANGES.md"
cp licenses/* "$OUT/licenses/"

# Intel's own license files for the OpenVINO runtime binaries, from the restored NuGet package.
OV=$(ls -d "$NUGET"/openvino.runtime.win/2026.4.1)
cp "$OV/LICENSE.txt" "$OUT/licenses/openvino/OpenVINO.runtime.win-packaging-LICENSE.txt"
cp "$OV"/licenses/docs/licensing/EULA.txt "$OV"/licenses/docs/licensing/redist.txt \
   "$OV"/licenses/docs/licensing/readme.txt "$OV"/licenses/docs/licensing/Apache_license.txt \
   "$OV"/licenses/docs/licensing/runtime-third-party-programs.txt \
   "$OV"/licenses/docs/licensing/onetbb_third-party-programs.txt \
   "$OV"/licenses/docs/licensing/onednn_third-party-programs.txt "$OUT/licenses/openvino/"
cp "$OV"/licenses/runtime/3rdparty/tbb/TBB-LICENSE "$OUT/licenses/openvino/TBB-LICENSE.txt"

# .NET runtime packs bundled by the self-contained publish.
for pack in microsoft.netcore.app.runtime.win-x64 microsoft.windowsdesktop.app.runtime.win-x64; do
    version=$(awk -F '"' -v name="runtimepack.$pack" 'tolower($2)==name {print $4; exit}' "$OUT/Ten4.deps.json")
    test -n "$version" || { echo "Missing runtime version for $pack" >&2; exit 1; }
    dir="$NUGET/$pack/$version"
    # Windows Desktop ships LICENSE only. Core also ships third-party notices.
    for f in "$dir"/LICENSE*; do
        test -s "$f"
        cp "$f" "$OUT/licenses/dotnet/$pack-$(basename "$f")"
    done
    for f in "$dir"/THIRD-PARTY-NOTICES*; do
        if [ "$pack" = microsoft.windowsdesktop.app.runtime.win-x64 ] && [ ! -e "$f" ]; then continue; fi
        test -s "$f"
        cp "$f" "$OUT/licenses/dotnet/$pack-$(basename "$f")"
    done
done

(cd "$DIST" && zip -qrX Ten4-windows-x64.zip Ten4)
ls -l "$DIST/Ten4-windows-x64.zip"
shasum -a 256 "$DIST/Ten4-windows-x64.zip"
