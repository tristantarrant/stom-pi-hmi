#!/bin/bash
#
# Package the prebuilt Flutter-Pi bundle (build/flutter-pi/aarch64-generic) into
# the stom-pi-hmi arm64 .deb.
#
# This exists because `dpkg-buildpackage` builds for the *host* architecture, and
# debian/control pins this package to arm64: on an amd64 workstation we stage the
# cross-built bundle by hand and let dpkg-deb assemble it. `make pi` produces the
# bundle, `make deb-pi` runs this script.
#
# The control file is derived from the `Package: stom-pi-hmi` stanza in
# debian/control (Version and Installed-Size added, debhelper substitution
# variables dropped), so the two packaging paths cannot drift apart.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
BUILD_DIR="$PROJECT_DIR/build/flutter-pi/aarch64-generic"

PKG=stom-pi-hmi
ARCH=arm64
VERSION="$(dpkg-parsechangelog -l "$SCRIPT_DIR/changelog" -S Version)" || {
    echo "error: cannot read the version from debian/changelog" >&2
    exit 1
}
STAGE_DIR="$PROJECT_DIR/build/${PKG}_${VERSION}_${ARCH}"

if [ ! -d "$BUILD_DIR" ]; then
    echo "error: $BUILD_DIR is missing; run 'make pi' first" >&2
    exit 1
fi

# Refuse to package a stale bundle: `make deb-pi` does not rebuild the Dart
# code, and a bundle from before the latest lib/ change would install an old
# HMI (which looks like a bug in the new package).
if [ -f "$BUILD_DIR/app.so" ]; then
    newer="$(find "$PROJECT_DIR/lib" "$PROJECT_DIR/assets" "$PROJECT_DIR/pubspec.yaml" \
        -type f -newer "$BUILD_DIR/app.so" -print -quit 2>/dev/null || true)"
    if [ -n "$newer" ]; then
        echo "error: the flutter-pi bundle is older than $newer" >&2
        echo "       run 'make pi' before 'make deb-pi'" >&2
        exit 1
    fi
fi

echo "Staging $PKG ${VERSION} (${ARCH})..."
rm -rf "$STAGE_DIR"
install -d "$STAGE_DIR/DEBIAN"

# --- maintainer scripts -------------------------------------------------------
# Copied verbatim: this path does not run debhelper, so the scripts must be
# self-contained (no #DEBHELPER# markers). The postinst enables/starts the unit
# and restarts it on upgrade.
for script in postinst prerm postrm; do
    install -D -m 755 "$SCRIPT_DIR/${PKG}.${script}" "$STAGE_DIR/DEBIAN/${script}"
done

# --- application bundle ------------------------------------------------------
install -d "$STAGE_DIR/usr/lib/stom-pi-hmi"
cp -a "$BUILD_DIR"/. "$STAGE_DIR/usr/lib/stom-pi-hmi/"

# Build stamp read by the HMI's Information panel (it sits next to the binary).
# The commit only comes from git: this tree usually has no .git, and a stale
# lib/version.dart would label the package with someone else's build.
if [ -d "$PROJECT_DIR/.git" ]; then
    COMMIT="$(git -C "$PROJECT_DIR" rev-parse --short HEAD 2>/dev/null || true)"
    if [ -n "$COMMIT" ] && [ -n "$(git -C "$PROJECT_DIR" status --porcelain 2>/dev/null)" ]; then
        COMMIT="$COMMIT-dirty"
    fi
fi
{
    echo "version=$VERSION"
    echo "date=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "commit=${COMMIT:-unknown}"
} > "$STAGE_DIR/usr/lib/stom-pi-hmi/build-info"
chmod 644 "$STAGE_DIR/usr/lib/stom-pi-hmi/build-info"

install -D -m 755 "$SCRIPT_DIR/${PKG}.sh"      "$STAGE_DIR/usr/bin/${PKG}"
install -D -m 644 "$SCRIPT_DIR/${PKG}.service" "$STAGE_DIR/usr/lib/systemd/system/${PKG}.service"
install -D -m 644 "$SCRIPT_DIR/${PKG}.conf"    "$STAGE_DIR/etc/ld.so.conf.d/${PKG}.conf"

# sudo drops any file in sudoers.d whose name contains a dot, and requires 0440.
install -D -m 0440 "$SCRIPT_DIR/${PKG}.sudoers" "$STAGE_DIR/etc/sudoers.d/${PKG}"

# Wi-Fi access point helper (root, via the sudoers drop-in) and its conffile.
install -D -m 755 "$SCRIPT_DIR/stom-pi-ap"      "$STAGE_DIR/usr/libexec/stom-pi-ap"
install -D -m 644 "$SCRIPT_DIR/stom-pi-ap.conf" "$STAGE_DIR/etc/stom-pi/ap.conf"

# This path does not run debhelper, so the conffiles have to be declared by
# hand. Only the new AP conffile is listed: declaring the pre-existing
# sudoers/ld.so files would make dpkg treat their on-disk copies as locally
# modified during this upgrade (possible prompt, and keeping the old sudoers
# would break the helper). debhelper's dh_installdeb handles the rules path.
printf '/etc/stom-pi/ap.conf\n' > "$STAGE_DIR/DEBIAN/conffiles"
chmod 644 "$STAGE_DIR/DEBIAN/conffiles"

# --- control -----------------------------------------------------------------
SIZE="$(du -sk "$STAGE_DIR" | awk '{print $1}')"

python3 - "$SCRIPT_DIR/control" "$PKG" "$VERSION" "$ARCH" "$SIZE" > "$STAGE_DIR/DEBIAN/control" <<'PY'
import sys

control_path, pkg, version, arch, size = sys.argv[1:6]

# Split debian/control into paragraphs, keeping multi-line field values.
stanzas, current = [], []
for raw in open(control_path):
    line = raw.rstrip('\n')
    if not line.strip():
        if current:
            stanzas.append(current)
            current = []
        continue
    current.append(line)
if current:
    stanzas.append(current)


def parse(lines):
    fields = {}
    for line in lines:
        if line[0] in ' \t' and fields:
            key = next(reversed(fields))
            fields[key].append(line.strip())
        else:
            key, _, value = line.partition(':')
            fields[key.strip()] = [value.strip()] if value.strip() else []
    return fields


source = next(parse(s) for s in stanzas if s[0].startswith('Source:'))
binary = next(parse(s) for s in stanzas if s[0] == 'Package: %s' % pkg)

# Dependencies: flatten, drop debhelper substitution placeholders (${misc:Depends}
# is empty for this package) and the empty entries they leave behind.
depends = []
for entry in ' '.join(binary.get('Depends', [])).split(','):
    entry = entry.strip()
    if entry and '$' not in entry:
        depends.append(entry)

out = [
    'Package: %s' % pkg,
    'Architecture: %s' % arch,
    'Version: %s' % version,
    'Installed-Size: %s' % size,
    'Maintainer: %s' % ' '.join(source['Maintainer']),
]
if depends:
    out.append('Depends: %s' % ', '.join(depends))
for field in ('Replaces', 'Conflicts', 'Provides'):
    if field in binary:
        out.append('%s: %s' % (field, ' '.join(binary[field])))

# Description keeps its long-form continuation lines (one leading space each).
description = binary['Description']
out.append('Description: %s' % description[0])
for line in description[1:]:
    out.append(' %s' % line)

print('\n'.join(out))
PY

# --- build -------------------------------------------------------------------
dpkg-deb --root-owner-group --build "$STAGE_DIR" \
    "$PROJECT_DIR/build/${PKG}_${VERSION}_${ARCH}.deb"

echo "Built: build/${PKG}_${VERSION}_${ARCH}.deb"
