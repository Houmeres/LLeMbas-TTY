#!/usr/bin/env bash
# Package LLeMbas TTY for Linux from a finished build: a .deb and a tarball with the same tree.
#
#   llembas/packaging/package.sh [target-dir] [out-dir]     (default: target, llembas/packaging/dist)
#
# Expects: the three release binaries in <target-dir>/release, and the verified LLeMbas CLI in
# llembas/packaging/bin/lembas (scripts/fetch-cli.sh). Builds nothing itself.
#
# The tree (the tarball has it under llembas-tty-<version>/, the .deb under /):
#   usr/lib/llembas-tty/            llembas-tty, llembas-tty-gui, llembas-tty-mux-server, lembas
#   usr/bin/                        links to the three terminal binaries (not to lembas: the CLI
#                                   a person installed themselves stays the one on PATH)
#   usr/share/llembas-tty/shell/    shell integration: llembas-tty.sh, wezterm.sh, autocomplete.*
#   usr/share/llembas-tty/lua/      the LLeMbas layer's source, to read (the binary has it built in)
#   usr/share/applications, metainfo, icons/hicolor
#   usr/share/doc/llembas-tty/      licences: ours and WezTerm's (LICENSE.md, licenses/), the
#                                   CLI's (LICENSES-lembas.txt), README, CHANGELOG
#   etc/profile.d/llembas-tty.sh    (.deb only)
set -euo pipefail
cd "$(dirname "$0")/../.."

TARGET="${1:-target}"
OUT="${2:-llembas/packaging/dist}"
VERSION="$(tr -d '[:space:]' < VERSION)"
ARCH="$(dpkg --print-architecture)"
REL="$TARGET/release"
CLI=llembas/packaging/bin/lembas

for b in llembas-tty llembas-tty-gui llembas-tty-mux-server; do
  [ -x "$REL/$b" ] || { echo "package: $REL/$b is not built" >&2; exit 1; }
done
[ -x "$CLI" ] || { echo "package: $CLI is missing (run scripts/fetch-cli.sh)" >&2; exit 1; }
[ "$("$CLI" --version)" = "$(tr -d '[:space:]' < llembas-cli.version)" ] \
  || { echo "package: $CLI is not the version in llembas-cli.version" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "${work:?}"' EXIT
root="$work/root"

lib="$root/usr/lib/llembas-tty"
share="$root/usr/share/llembas-tty"
doc="$root/usr/share/doc/llembas-tty"
install -d "$lib" "$root/usr/bin" "$share/shell" "$share/lua/llembas" "$doc"

for b in llembas-tty llembas-tty-gui llembas-tty-mux-server; do
  install -m755 -s "$REL/$b" "$lib/$b"
  ln -s "../lib/llembas-tty/$b" "$root/usr/bin/$b"
done
# Not stripped: the CLI is a compiled bundle that carries its program after the executable.
install -m755 "$CLI" "$lib/lembas"

install -m644 llembas/shell/llembas-tty.sh llembas/shell/autocomplete.bash llembas/shell/autocomplete.zsh "$share/shell/"
install -m644 assets/shell-integration/wezterm.sh "$share/shell/wezterm.sh"
install -m644 llembas/lua/default-config.lua "$share/lua/default-config.lua"
install -m644 llembas/lua/llembas/init.lua llembas/lua/llembas/core.lua "$share/lua/llembas/"

install -Dm644 llembas/packaging/eu.llembas.tty.desktop "$root/usr/share/applications/eu.llembas.tty.desktop"
install -Dm644 llembas/packaging/eu.llembas.tty.appdata.xml "$root/usr/share/metainfo/eu.llembas.tty.appdata.xml"
for size in 128 256 512; do
  install -Dm644 "llembas/packaging/icons/eu.llembas.tty-$size.png" \
    "$root/usr/share/icons/hicolor/${size}x${size}/apps/eu.llembas.tty.png"
done
install -Dm644 llembas/packaging/icons/eu.llembas.tty.svg "$root/usr/share/icons/hicolor/scalable/apps/eu.llembas.tty.svg"

install -m644 LICENSE.md README.md CHANGELOG.md "$doc/"
install -d "$doc/licenses"
install -m644 licenses/* "$doc/licenses/"
"$CLI" --licenses > "$doc/LICENSES-lembas.txt"
chmod 644 "$doc/LICENSES-lembas.txt"
[ -s "$doc/LICENSES-lembas.txt" ] || { echo "package: the CLI printed no licences" >&2; exit 1; }

mkdir -p "$OUT"

# The tarball: the tree as it is, to unpack anywhere (the binaries find each other and the CLI
# by their own location; source usr/share/llembas-tty/shell/llembas-tty.sh from the shell's rc).
name="llembas-tty-$VERSION-linux-$ARCH"
cp -a "$root" "$work/$name"
tar -C "$work" --owner=0 --group=0 --numeric-owner -cJf "$OUT/$name.tar.xz" "$name"

# The .deb. Debian sorts 1.0.0-beta.1 above 1.0.0 (what follows the dash is a revision), so a
# beta's package says ~beta, which sorts below its release.
debver="${VERSION/-/\~}"
install -Dm644 llembas/packaging/profile.sh "$root/etc/profile.d/llembas-tty.sh"
install -d "$root/DEBIAN"
mkdir -p "$work/shlibs/debian"
: > "$work/shlibs/debian/control"
depends="$(cd "$work/shlibs" && dpkg-shlibdeps -O -e "$lib/llembas-tty" -e "$lib/llembas-tty-gui" -e "$lib/llembas-tty-mux-server" 2>/dev/null | sed -n 's/^shlibs:Depends=//p')"
[ -n "$depends" ] || { echo "package: could not work out the library dependencies" >&2; exit 1; }
cat > "$root/DEBIAN/control" <<CONTROL
Package: llembas-tty
Version: $debver
Architecture: $ARCH
Maintainer: LLeMbas <houmeres@houmeres.sk>
Section: utils
Priority: optional
Homepage: https://llembas.eu
Depends: $depends
Description: A terminal with LLeMbas built in
 LLeMbas TTY is a terminal emulator and multiplexer, a fork of WezTerm,
 with the LLeMbas agent built in. By default it is an ordinary terminal.
 It installs beside WezTerm and shares nothing with it.
CONTROL
echo "/etc/profile.d/llembas-tty.sh" > "$root/DEBIAN/conffiles"
# The file is named by the version as written (a dash): a forge's upload turns ~ into a dot, and
# SHA256SUMS would then name a file that is not there. The package's own Version keeps the ~.
dpkg-deb --root-owner-group -b "$root" "$OUT/llembas-tty_${VERSION}_${ARCH}.deb" >/dev/null
base="${VERSION%%-*}"
if [ "$VERSION" != "$base" ]; then
  dpkg --compare-versions "$debver" lt "$base" || { echo "package: $debver does not sort below $base" >&2; exit 1; }
fi

ls -l "$OUT"
