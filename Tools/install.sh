#!/bin/bash
# Install a self-contained command in the current user's prefix. No daemon.
set -euo pipefail
cd "$(dirname "$0")/.."
prefix="${PREFIX:-$HOME/.local}"
[[ "$prefix" == /* && "$prefix" != "/" && "$prefix" != *$'\n'* ]] || { echo "Use an absolute prefix" >&2; exit 1; }
exe="$prefix/bin/fluxwake-fabric"
base="$prefix/libexec/fluxwake-fabric"
if [[ -e "$exe" || -L "$exe" ]]; then
    [[ -L "$exe" && "$(readlink "$exe")" == "$base/current/bin/fluxwake-fabric" ]] || {
        echo "Existing $exe belongs to a different installation" >&2; exit 1;
    }
fi
if [[ -e "$base/current" && ! -L "$base/current" ]]; then echo "Unexpected install directory" >&2; exit 1; fi
python3 -IB -c 'import sys; assert sys.version_info >= (3,9), "Python 3.9 or later required"'
swift build -c release --product fabric-fluid
bin="$(swift build -c release --show-bin-path)"
mkdir -p "$prefix/bin" "$base"
stage="$(mktemp -d "$base/build-XXXXXXXX")"
mkdir -p "$stage"/{bin,Tools,.build/release}
cp "$bin/fabric-fluid" "$stage/.build/release/"
for name in Fluid MetalCore; do
    dir="$bin/FluxwakeFabric_$name.bundle"
    [[ -d "$dir" ]] && cp -R "$dir" "$stage/.build/release/"
done
cp Tools/{fabric,topology.py} "$stage/Tools/"
cp LICENSE "$stage/"
cat > "$stage/bin/fluxwake-fabric" <<'CLI'
#!/bin/bash
set -eu
root="$(cd "$(dirname "$(readlink "$0" || echo "$0")")/.." && pwd -P)"
if [[ "${1:-}" == "map" ]]; then
    shift
    exec python3 -IB "$root/Tools/topology.py" "$@"
fi
exec python3 -IB "$root/Tools/fabric" "$@"
CLI
chmod +x "$stage/bin/fluxwake-fabric" "$stage/Tools/fabric"
"$stage/.build/release/fabric-fluid" --help >/dev/null
test -d "$stage/.build/release/FluxwakeFabric_Fluid.bundle"
python3 -IB - "$base" "$stage" <<'PY'
from pathlib import Path
import os, sys
base, stage = map(Path, sys.argv[1:])
tmp = base / (stage.name + ".tmp")
tmp.symlink_to(stage.name)
os.replace(tmp, base/"current")
PY
if [[ ! -L "$exe" ]]; then ln -s "$base/current/bin/fluxwake-fabric" "$exe"; fi
printf 'Installed %s\nRun "%s" doctor\n' "$exe" "$exe"
