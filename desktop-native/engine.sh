#!/bin/sh
# Puts Eti's local engine and its own Python into an app's Resources, so Etc. runs on a Mac
# without this repo, Xcode or a system Python. Called by build.sh.
#   sh desktop-native/engine.sh <Resources folder>
# ETC_SYSTEM_PYTHON=1 leaves the runtime out (the app then uses /usr/bin/python3).
set -eu

here=$(cd "$(dirname "$0")" && pwd)
repo=$(dirname "$here")
resources=$1

engine="$resources/engine"
if [ -z "$resources" ] || [ "$resources" = / ] || [ -e "$engine" ] || [ -e "$resources/python" ]; then
    echo "engine.sh: use a fresh Resources folder." >&2
    exit 1
fi
if [ -n "${ETC_RELEASE:-}" ] && [ -n "${ETC_SYSTEM_PYTHON:-}" ]; then
    echo "engine.sh: release builds require bundled Python." >&2
    exit 1
fi
mkdir -p "$engine/docs/marble-reference/upstream"
# Only what the two helpers read at run time: no tests, no caches, no .env, no Git data.
(cd "$repo" && find backend -type f \( -name '*.py' -o -name '*.json' -o -name '*.js' \) ! -path 'backend/tests/*' -print) |
    while IFS= read -r file; do
        mkdir -p "$engine/$(dirname "$file")"
        cp "$repo/$file" "$engine/$file"
    done
mkdir -p "$engine/demo-kit"
for part in "$repo"/demo-kit/case-*; do
    cp -R "$part" "$engine/demo-kit/"
done
for part in app data; do
    cp -R "$repo/docs/marble-reference/upstream/$part" "$engine/docs/marble-reference/upstream/$part"
done

if [ -n "${ETC_SYSTEM_PYTHON:-}" ]; then
    echo "engine.sh: runtime left out (ETC_SYSTEM_PYTHON). This app needs /usr/bin/python3." >&2
    exit 0
fi

# Pinned build from github.com/astral-sh/python-build-standalone. Change version and both hashes together.
release=20261211
version=3.12.16
case "$(uname -m)" in
    arm64) arch=aarch64; sum=3bd0bed8be496ce15ab7cd4e6d0426a43d72c238c3e101a618f078b8204ce937 ;;
    x86_64) arch=x86_64; sum=d09ad35535460dab4e0138ff7773c6d28694efa012898b5ae82d278e9d6f157d ;;
    *) echo "engine.sh: no runtime for $(uname -m)." >&2; exit 1 ;;
esac
name="cpython-$version+$release-$arch-apple-darwin-install_only_stripped.tar.gz"
cache="${ETC_CACHE:-$HOME/Library/Caches/etc-build}"
archive="$cache/$name"
matches() { [ -f "$1" ] && [ "$(shasum -a 256 "$1" | cut -d ' ' -f 1)" = "$sum" ]; }
if ! matches "$archive"; then
    mkdir -p "$cache"
    url="https://github.com/astral-sh/python-build-standalone/releases/download/$release/$(printf %s "$name" | sed 's/+/%2B/')"
    if ! curl -fsSL --retry 2 --connect-timeout 15 -o "$archive.part" "$url"; then
        rm -f "$archive.part"
        if [ -n "${ETC_RELEASE:-}" ]; then echo "engine.sh: could not download the Python runtime." >&2; exit 1; fi
        echo "engine.sh: WARNING: no network for the Python runtime. This build needs /usr/bin/python3." >&2
        exit 0
    fi
    if ! matches "$archive.part"; then
        rm -f "$archive.part"
        echo "engine.sh: the downloaded Python runtime has the wrong checksum. Nothing was used." >&2
        exit 1
    fi
    mv "$archive.part" "$archive"
fi
tar -xzf "$archive" -C "$resources"   # one top folder: python/

# Parts a headless helper never uses.
lib="$resources/python/lib/python3.12"
rm -rf "$resources/python/include" "$resources/python/share" "$lib/test" "$lib/idlelib" "$lib/tkinter" \
    "$lib/turtledemo" "$lib/ensurepip" "$lib/lib2to3" "$lib/site-packages" "$lib"/config-3.12-* \
    "$resources"/python/lib/tcl* "$resources"/python/lib/tk* "$resources"/python/lib/itcl* "$resources"/python/lib/thread* \
    "$resources"/python/lib/libtcl* "$resources"/python/lib/libtk* "$lib"/lib-dynload/_tkinter* "$resources/python/lib/pkgconfig"
find "$resources/python/bin" -mindepth 1 ! -name python3.12 ! -name python3 -delete
find "$resources/python" -name __pycache__ -type d -prune -exec rm -rf {} +

# Only builds containing Teach Eti need the native bridges. Stage them after
# stripping the stock site-packages and before signing the runtime's .so files.
if [ -f "$engine/backend/watch/teach_mac.py" ] || [ -f "$engine/backend/executor/mac_driver.py" ] || \
    [ -f "$engine/backend/watch/confidence.py" ]; then
    "$resources/python/bin/python3" -I -S -B "$here/bundle_bridges.py" "$cache" "$lib/site-packages"
fi

# Compile now: the app never writes into itself (that would break its signature), and starts faster.
"$resources/python/bin/python3" -I -m compileall -q -f --invalidation-mode unchecked-hash \
    -s "$resources" -p /Etc.app/Contents/Resources "$lib" "$engine/backend"
