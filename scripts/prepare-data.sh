#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
build="$root/.build"
downloads="$build/downloads"
stage="$build/nova-data"
model_url=https://github.com/nova-ime/nova-model/releases/download/v1
dict_url=https://github.com/amzxyz/rime-wanxiang/releases/download/v18.1.8/rime-wanxiang-zrm-fuzhu.zip

mkdir -p "$downloads" "$stage/nova_lm" "$stage/nova_themes" "$stage/plugins"
download() {
    local url=$1 path=$2
    if [[ ! -s "$path" ]]; then
        curl --fail --location --silent --show-error --retry 2 -o "$path.part" "$url"
        mv -f -- "$path.part" "$path"
    fi
}
for file in SHA256SUMS gpt2.gguf charmap.tsv; do
    download "$model_url/$file" "$downloads/$file"
done
(cd "$downloads" && sha256sum --check SHA256SUMS)

download "$dict_url" "$downloads/zrm.zip"
printf '%s  %s\n' cd4ce8e745fbedd5a269f80e92023a7f88e8a994e8ded26b2192e8e0a4e5e644 "$downloads/zrm.zip" | sha256sum --check
tables=(zi.pro jichu.pro cuoyin.pro duoyin.pro diming.pro mingren.pro yiren.pro)
if [[ ! -s "$downloads/nova_wx.dict.yaml" || ! -s "$downloads/nova_wx_jp.dict.yaml" ||
      "$downloads/zrm.zip" -nt "$downloads/nova_wx.dict.yaml" ||
      "$root/scripts/wanxiang/wx2nova.py" -nt "$downloads/nova_wx.dict.yaml" ]]; then
    unzip -oq "$downloads/zrm.zip" -d "$downloads/zrm"
    python3 -I "$root/scripts/wanxiang/wx2nova.py" \
        "$downloads/zrm/dicts" "$downloads/nova_wx.dict.yaml" nova_wx "${tables[@]}"
fi

# Regenerate the shipped core auxiliary tables against the pinned lexicon release.
declare -A aux_sha=(
    [zrm]=cd4ce8e745fbedd5a269f80e92023a7f88e8a994e8ded26b2192e8e0a4e5e644
    [flypy]=9080f333dbd7006d91d0ae8b22f79e4b479ed42142364ec3b6a8ca6fc2d8b588
    [moqi]=13bb744be26baae2d104120116415c069929928c54559f259005f327ca2a4c49
)
for scheme in zrm flypy moqi; do
    source="$downloads/$scheme.zip"
    table="$downloads/aux-$scheme.tsv"
    download "${dict_url%/*}/rime-wanxiang-$scheme-fuzhu.zip" "$source"
    printf '%s  %s\n' "${aux_sha[$scheme]}" "$source" | sha256sum --check
    if [[ ! -s "$table" || "$source" -nt "$table" ||
          "$root/scripts/wanxiang/aux_tables.py" -nt "$table" ]]; then
        unzip -oq "$source" -d "$downloads/$scheme"
        python3 -IB "$root/scripts/wanxiang/aux_tables.py" aux \
            "$downloads/$scheme/dicts" "$table.part" "${tables[@]}"
        mv -f -- "$table.part" "$table"
    fi
done

cp -R -- "$root/nova-schema/." "$stage/"
cp -R -- "$root/plugins/." "$stage/plugins/"
for engine in engine-classic engine-phonoshape; do
    python3 -IB "$root/settings/novaplugin.py" check "$stage/plugins/$engine"
done
for scheme in zrm flypy moqi; do
    plugin="$stage/plugins/aux-$scheme"
    fixes="$root/scripts/wanxiang/aux_fixes/$scheme.tsv"
    if [[ -f "$fixes" ]]; then
        python3 -IB "$root/scripts/wanxiang/aux_tables.py" fix "$downloads/aux-$scheme.tsv" "$fixes" "$plugin/codes.tsv"
    else
        cp -- "$downloads/aux-$scheme.tsv" "$plugin/codes.tsv"
    fi
    python3 -IB "$root/settings/novaplugin.py" seal "$plugin"
done
cp -- "$root/.deps/rime-prelude/"{key_bindings,punctuation}.yaml "$stage/"
cp -- "$root/nova-ui/themes/"*.yaml "$stage/nova_themes/"
install -m644 "$root/nova-ui/schema/theme_spec.json" "$stage/nova_themes/"
cp -- "$downloads/"{gpt2.gguf,charmap.tsv} "$stage/nova_lm/"
cp -- "$downloads/"{nova_wx,nova_wx_jp}.dict.yaml "$stage/"
# Engine 2.0 seeks by the first two syllables, independently of the selected
# auxiliary table. Its base uses compact, undelimited codes and original weights.
base="$downloads/nova_wx.base.txt"
if [[ ! -s "$base" || "$downloads/zrm.zip" -nt "$base" ||
      "$root/scripts/wanxiang/aux_tables.py" -nt "$base" ||
      "$root/scripts/wanxiang/wx2nova.py" -nt "$base" ]]; then
    [[ -d "$downloads/zrm/dicts" ]] || unzip -oq "$downloads/zrm.zip" -d "$downloads/zrm"
    python3 -IB "$root/scripts/wanxiang/aux_tables.py" base \
        "$downloads/zrm/dicts" "$base.part" "${tables[@]}"
    mv -f -- "$base.part" "$base"
fi
mkdir -p "$stage/nova_aux"
python3 -IB "$root/scripts/phonoshape/index.py" "$base" "$stage/nova_aux" --metadata "$root"
if [[ ! -s "$stage/aux-base.tsv.gz" || "$downloads/nova_wx_jp.dict.yaml" -nt "$stage/aux-base.tsv.gz" ]]; then
    awk -F '\t' 'body { gsub(/~/, "", $2); print $1 "\t" $2 "\t" $3 } /^\.\.\.$/ { body=1 }' \
        "$downloads/nova_wx_jp.dict.yaml" | gzip -n > "$stage/aux-base.tsv.gz.part"
    mv -f -- "$stage/aux-base.tsv.gz.part" "$stage/aux-base.tsv.gz"
fi

"$build/engine/nova-deploy" "$stage"
rm -f -- "$stage/"{nova_wx,nova_wx_jp}.dict.yaml "$stage/"{installation,user}.yaml
