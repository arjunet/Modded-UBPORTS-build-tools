#!/bin/bash
# Build a stock-style vendor_dlkm partition image from the installed module
# tree. Optional: only needed when the Android side must load modules from a
# vendor_dlkm partition instead of the rootfs.
#
# deviceinfo:
#   deviceinfo_vendor_dlkm_modules        optional list file (one .ko name per
#                                         line); default: every module under
#                                         extra/ in the installed tree
#   deviceinfo_vendor_dlkm_blocklist      optional file(s) with
#                                         "blocklist <name>" lines
#   deviceinfo_vendor_dlkm_etc_files      optional dir copied to etc/ (e.g.
#                                         insmod cfg scripts)
#   deviceinfo_vendor_dlkm_file_contexts  selinux file_contexts for the image
#                                         (path relative to the port dir or
#                                         the download dir)
#   deviceinfo_vendor_kernel_boot_modules first-stage modules; excluded from
#                                         this image's modules.load
#   deviceinfo_vendor_dlkm_flatten        also build a flat lib/modules image
#                                         (vendor_dlkm.flatten.img)
set -ex

TMPDOWN=$(realpath "$1")
INSTALL_MOD_PATH=$(realpath "$2")
OUT=$(realpath -m "$3")

HERE=$(pwd)
source "${HERE}/deviceinfo"

# build_image and its helpers come with the kernel build tools
export PATH="$TMPDOWN/build-tools/path/linux-x86:$TMPDOWN/kernel-build-tools/linux-x86/bin:$PATH"

modules_dep="$(find "$INSTALL_MOD_PATH"/ -type f -name modules.dep)"
modules="$(dirname "$modules_dep")"
kernel_release="$(basename "$modules")"

resolve_path() {
    # port dir first, then the extra kernel repos
    if [ -e "$HERE/$1" ]; then echo "$HERE/$1"; else echo "$TMPDOWN/$1"; fi
}

STAGING="$TMPDOWN/vendor_dlkm_staging"
rm -rf "$STAGING"
DEST="$STAGING/lib/modules/$kernel_release"
mkdir -p "$DEST"

# Select modules: listed ones, or everything under extra/
declare -A selected
if [ -n "$deviceinfo_vendor_dlkm_modules" ]; then
    while read -r mod; do
        [ -z "$mod" ] && continue
        case "$mod" in \#*) continue ;; esac
        selected["$(basename "${mod%.ko}").ko"]=1
    done < "$(resolve_path "$deviceinfo_vendor_dlkm_modules")"
else
    while IFS= read -r f; do
        selected["$(basename "$f")"]=1
    done < <(find "$modules/extra" -type f -name '*.ko' 2>/dev/null)
fi

# Apply blocklists: blocklisted modules stay in the image but are listed in
# modules.blocklist (Android's modprobe blocklist semantics)
: > "$DEST/modules.blocklist"
for bl in $deviceinfo_vendor_dlkm_blocklist; do
    grep -E '^blocklist ' "$(resolve_path "$bl")" >> "$DEST/modules.blocklist" || true
done

# Copy the selected modules preserving their tree layout, then regenerate
# module metadata for the subset
copied=()
while IFS= read -r f; do
    name="$(basename "$f")"
    [ -n "${selected[$name]:-}" ] || continue
    rel="${f#"$modules"/}"
    mkdir -p "$DEST/$(dirname "$rel")"
    cp "$f" "$DEST/$rel"
    copied+=("$name")
done < <(find "$modules" -type f -name '*.ko')

depmod -b "$STAGING" "$kernel_release"

# modules.load: every included module, minus what first-stage already loads
# and minus blocklisted ones
printf '%s\n' "${copied[@]}" | sort > "$DEST/modules.load"
if [ -n "$deviceinfo_vendor_kernel_boot_modules" ] && [ -f "$HERE/$deviceinfo_vendor_kernel_boot_modules" ]; then
    grep -x -v -F -f <(sed 's|.*/||' "$HERE/$deviceinfo_vendor_kernel_boot_modules") \
        "$DEST/modules.load" > "$DEST/modules.load.tmp" || true
    mv "$DEST/modules.load.tmp" "$DEST/modules.load"
fi
if [ -s "$DEST/modules.blocklist" ]; then
    grep -x -v -F -f <(sed 's/^blocklist //' "$DEST/modules.blocklist") \
        "$DEST/modules.load" > "$DEST/modules.load.tmp" || true
    mv "$DEST/modules.load.tmp" "$DEST/modules.load"
fi

if [ -n "$deviceinfo_vendor_dlkm_etc_files" ]; then
    mkdir -p "$STAGING/etc"
    cp -r "$(resolve_path "$deviceinfo_vendor_dlkm_etc_files")"/. "$STAGING/etc/"
fi

build_dlkm_image() {
    local staging=$1 out=$2
    local props="$TMPDOWN/vendor_dlkm.props"
    cat > "$props" <<EOF
fs_type=ext4
use_dynamic_partition_size=true
ext_mkuserimg=mkuserimg_mke2fs
ext4_share_dup_blocks=true
mount_point=vendor_dlkm
EOF
    if [ -n "$deviceinfo_vendor_dlkm_file_contexts" ]; then
        echo "selinux_fc=$(resolve_path "$deviceinfo_vendor_dlkm_file_contexts")" >> "$props"
    fi
    build_image "$staging" "$props" "$out" /dev/null
    "$TMPDOWN/avb/avbtool" add_hashtree_footer --image "$out" \
        --partition_name vendor_dlkm --hash_algorithm sha256
}

build_dlkm_image "$STAGING" "$OUT"

# Flat variant: all modules directly in /lib/modules with deps rewritten for
# mounting at /vendor (what UT's overlay mounts)
if [ "$deviceinfo_vendor_dlkm_flatten" = "true" ]; then
    FLAT="$TMPDOWN/vendor_dlkm_flatten"
    rm -rf "$FLAT"
    mkdir -p "$FLAT/lib/modules"
    find "$DEST" -type f -name '*.ko' -exec cp {} "$FLAT/lib/modules/" \;
    set +x
    while read -r line; do
        printf '/vendor/lib/modules/%s:' "$(basename "${line%:*}")"
        deps="${line#*:}"
        if [ "$deps" ]; then
            for m in $(basename -a $deps); do
                printf ' /vendor/lib/modules/%s' "$m"
            done
        fi
        echo
    done < "$DEST/modules.dep" > "$FLAT/lib/modules/modules.dep"
    set -x
    for f in modules.load modules.blocklist modules.alias modules.softdep; do
        [ -f "$DEST/$f" ] && cp "$DEST/$f" "$FLAT/lib/modules/"
    done
    [ -d "$STAGING/etc" ] && cp -r "$STAGING/etc" "$FLAT/"
    build_dlkm_image "$FLAT" "${OUT%.img}.flatten.img"
fi
