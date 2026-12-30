#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
version=${1:-}
directory=${2:-}
archive="nova-linux-$version-arch-x86_64.tar.gz"
if [[ $# != 2 || ! "$version" =~ ^v[0-9]+(\.[0-9]+){2,3}(-(beta|rc)\.[1-9][0-9]*)?(-niri\.[1-9][0-9]*)?$ || ! -s "$directory/$archive" ]]; then
    printf 'Usage: %s RELEASE_TAG ASSET_DIRECTORY\n' "$0" >&2
    exit 2
fi

: "${NOVA_OSS_BUCKET:?Set NOVA_OSS_BUCKET}"
: "${NOVA_OSS_ENDPOINT:?Set NOVA_OSS_ENDPOINT}"
: "${NOVA_OSS_REGION:?Set NOVA_OSS_REGION}"
: "${NOVA_MIRROR_BASE_URL:?Set NOVA_MIRROR_BASE_URL}"
: "${OSS_ACCESS_KEY_ID:?Set the OSS access key ID}"
: "${OSS_ACCESS_KEY_SECRET:?Set the OSS access key secret}"
# Only the authenticated upload needs access to these credentials.
access_id=$OSS_ACCESS_KEY_ID
access_secret=$OSS_ACCESS_KEY_SECRET
unset OSS_ACCESS_KEY_ID OSS_ACCESS_KEY_SECRET
base=${NOVA_MIRROR_BASE_URL%/}
if [[ ! "$base" =~ ^https://[A-Za-z0-9.-]+/nova-linux$ ]]; then
    printf 'NOVA_MIRROR_BASE_URL must be an HTTPS download URL ending in /nova-linux.\n' >&2
    exit 2
fi
url="$base/releases/$version"
directory=$(cd -- "$directory" && pwd)

temp=$(mktemp -d)
trap 'rm -r -- "$temp"' EXIT
tool_version=2.4.1
tool_name="ossutil-$tool_version-linux-amd64"
download=(curl --proto '=https' --proto-redir '=https' --silent --show-error --location --retry 3 --connect-timeout 15 --max-time 360)
if [[ -n ${NOVA_OSSUTIL_ZIP:-} ]]; then
    cp -- "$NOVA_OSSUTIL_ZIP" "$temp/ossutil.zip"
else
    "${download[@]}" --fail "https://gosspublic.alicdn.com/ossutil/v2/$tool_version/$tool_name.zip" -o "$temp/ossutil.zip"
fi
printf '%s  %s\n' 57ee4c56796a40144acd6b0b96b53b4ba75e5cec09c01d8d0313c09a5524022f "$temp/ossutil.zip" | sha256sum -c
unzip -q "$temp/ossutil.zip" -d "$temp"
ossutil="$temp/$tool_name/ossutil"
options=(--region "$NOVA_OSS_REGION" --endpoint "https://$NOVA_OSS_ENDPOINT" --loglevel off --read-timeout 360)

(cd -- "$directory" && sha256sum -- "$archive") > "$temp/SHA256SUMS"
sed -e "s|@NOVA_RELEASE_TAG@|$version|" -e "s|@NOVA_MIRROR_RELEASE_URL@|$url|" \
    "$root/scripts/install-arch-cn.sh" > "$temp/install-arch-cn.sh"
bash -n "$temp/install-arch-cn.sh"
if [[ "$version" == *-niri.* ]]; then
    source="nova-linux-$version-source.tar.gz"
    test -s "$directory/$source"
    (cd -- "$directory" && sha256sum -- "$source") >>"$temp/SHA256SUMS"
    (cd -- "$temp" && sha256sum -- install-arch-cn.sh) >>"$temp/SHA256SUMS"
fi

upload() {
    local path=$1 name=$2 status content_type='text/plain; charset=utf-8'
    if [[ "$name" == *.tar.gz ]]; then content_type=application/gzip; fi
    status=$("${download[@]}" --output "$temp/public-download" --write-out '%{http_code}' "$url/$name")
    case "$status" in
        200) ;;
        404)
            OSS_ACCESS_KEY_ID="$access_id" OSS_ACCESS_KEY_SECRET="$access_secret" \
                "$ossutil" api put-object --bucket "$NOVA_OSS_BUCKET" \
                    --key "nova-linux/releases/$version/$name" --body "file://$path" \
                    --object-acl public-read --content-type "$content_type" --forbid-overwrite \
                    --quiet "${options[@]}"
            "${download[@]}" --fail "$url/$name" -o "$temp/public-download"
            ;;
        *) printf 'Could not check the public mirror for %s (HTTP %s).\n' "$name" "$status" >&2; return 1 ;;
    esac
    if ! cmp -s -- "$path" "$temp/public-download"; then
        printf 'The public mirror content differs from the release asset %s.\n' "$name" >&2
        return 1
    fi
    printf 'Verified public download: %s\n' "$url/$name"
}

if [[ "$version" == *-niri.* ]]; then
    upload "$directory/$source" "$source"
fi
upload "$directory/$archive" "$archive"
upload "$temp/SHA256SUMS" SHA256SUMS
upload "$temp/install-arch-cn.sh" install-arch-cn.sh
install -m 644 "$temp/SHA256SUMS" "$directory/OSS-SHA256SUMS"
