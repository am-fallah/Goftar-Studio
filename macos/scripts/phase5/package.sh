#!/bin/bash
# Build the arm64 release candidate from local inputs. No Finder automation,
# Apple account, remote signing service or generated review data is needed.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
name='Goftar Studio'
version=1.0.0
output="${1:-$root/release/$version}"
case "$output" in /*) ;; *) output="$PWD/$output" ;; esac

dmg="Goftar-Studio-${version}-arm64.dmg"
[ "$(uname -m)" = arm64 ] && [ "$(uname -s)" = Darwin ] || { echo "Use an Apple Silicon Mac" >&2; exit 1; }
[ "$#" -le 1 ] || { echo "Usage: $0 [new-release-directory]" >&2; exit 2; }
if [ -e "$output" ] || [ -L "$output" ]; then
    echo "Already exists: $output. Choose a new output folder." >&2
    exit 1
fi

mkdir -p "$root/build/phase5"
work="$(mktemp -d "$root/build/phase5/package.XXXXXX")"
# Mount at a unique private path. The alias uses the actual HFS+ volume name.
volume="$work/$name"
stage="$work/candidate"
mkdir "$stage"
app="$stage/$name.app"
rw="$work/installer.dmg"
device=""
cleanup() {
    if [ -n "$device" ]; then hdiutil detach "$device" || return; fi
    if [ ! -e "$volume" ]; then rm -rf -- "$work"; fi
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP

GOFTAR_REVIEW=0 GOFTAR_BUILD_CONFIG=release "$root/scripts/phase2/build-app.sh" --output "$stage"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
cd "$root"
python3 -I scripts/phase4/bundle-audit.py --release "$app" > "$work/audit.json"
echo 'ca5104b40fb3767578f32853d073c3d009f5845760dce97b3fd3da2fcb2645e9  scripts/phase5/background.tiff' | shasum -a 256 -c -

# Avoid copying Finder metadata, host bookmarks, ACLs or resource forks from
# the development Mac. The two code signatures are embedded in Mach-O files.
mb=$(( $(du -sk "$app" | cut -f1) / 1024 + 80 ))
hdiutil create -size "${mb}m" -layout SPUD -fs HFS+ -volname "$name" -type UDIF "$rw"
hdiutil attach -nobrowse -noautoopen -owners off -mountpoint "$volume" "$rw"
# The partition map order varies by OS. Use the reserved mount path.
device="$volume"
test -d "$volume"
mkdir "$volume/.background"
cp -X scripts/phase5/background.tiff "$volume/.background/background.tiff"
cp -X native/Resources/Goftar.icns "$volume/.VolumeIcon.icns"
SetFile -a C "$volume"
ditto --noextattr --norsrc --noacl "$app" "$volume/$name.app"
# Leave the signed app free of FinderInfo. Finder hides .app by default.
ln -s /Applications "$volume/Applications"
python3 -I scripts/phase5/layout.py "$volume"
SetFile -a V "$volume/.background" "$volume/.DS_Store" "$volume/.VolumeIcon.icns"
test "$(readlink "$volume/Applications")" = /Applications
codesign --verify --deep --strict "$volume/$name.app"
diff -qr "$app" "$volume/$name.app"
hdiutil detach "$device"
device=""

hdiutil convert "$rw" -format UDZO -imagekey zlib-level=9 -o "$stage/$dmg"
codesign --sign - --timestamp=none --identifier com.goftarstudio.mac.dmg "$stage/$dmg"
codesign --verify --strict "$stage/$dmg"
hdiutil verify "$stage/$dmg"
(
    cd "$stage"
    { shasum -a 256 "$dmg"
      find "$name.app" -type f -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256
    } > SHA256SUMS
    shasum -a 256 -c SHA256SUMS > /dev/null
)
# Reserve a new directory only after all checks. Never replace a prior release.
mkdir -p "$(dirname "$output")"
mkdir "$output"
mv "$app" "$stage/$dmg" "$stage/SHA256SUMS" "$output/"
echo "Local candidate ready in $output"
