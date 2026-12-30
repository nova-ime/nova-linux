#!/usr/bin/env bash
set -euo pipefail

version='@NOVA_RELEASE_TAG@'
mirror='@NOVA_MIRROR_RELEASE_URL@'
if [[ ! "$version" =~ ^v[0-9]+(\.[0-9]+){2,3}(-(beta|rc)\.[1-9][0-9]*)?(-niri\.[1-9][0-9]*)?$ || "$mirror" != https://* ]]; then
    printf 'Download the versioned install-arch-cn.sh from the China mirror link in the Release notes.\n' >&2
    exit 2
fi

package="nova-linux-$version-arch-x86_64"
archive="$package.tar.gz"
temp=$(mktemp -d)
trap 'rm -r -- "$temp"' EXIT
download=(curl --proto '=https' --proto-redir '=https' --fail --silent --show-error --location --retry 3 --connect-timeout 15)
"${download[@]}" "$mirror/SHA256SUMS" -o "$temp/SHA256SUMS"
read -r digest filename extra < "$temp/SHA256SUMS"
if [[ ! "$digest" =~ ^[0-9a-f]{64}$ || "$filename" != "$archive" || -n "$extra" ]]; then
    printf 'The mirror checksum does not describe %s.\n' "$archive" >&2
    exit 1
fi
"${download[@]}" "$mirror/$archive" -o "$temp/$archive"
(cd -- "$temp" && printf '%s  %s\n' "$digest" "$archive" | sha256sum --check)
tar -xzf "$temp/$archive" -C "$temp"
test "$(cat "$temp/$package/VERSION")" = "$version"
"$temp/$package/install.sh" "$@"
