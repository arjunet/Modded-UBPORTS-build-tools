#!/bin/bash
set -ex

TMPDOWN=$(realpath $1)
KERNEL_OBJ=$(realpath $2)
RAMDISK=$(realpath $3)
OUT=$(realpath $4)
INSTALL_MOD_PATH="$(realpath $5)"

HERE=$(pwd)
SCRIPT="$(dirname "$(realpath "$0")")"/build
if [ ! -d "$SCRIPT" ]; then
    SCRIPT="$(dirname "$SCRIPT")"
fi

source "${HERE}/deviceinfo"
source "$SCRIPT/images_common_functions.sh"

setup_arch
detect_ramdisk_compression
prepare_recovery_ramdisk

gzip_compress_ramdisk
ramdisk_overlay_image

detect_kernel_image_type
detect_dtb

MKBOOTIMG="$TMPDOWN/android_system_tools_mkbootimg/mkbootimg.py"
INIT_BOOT_IMAGE="$(dirname "$OUT")/init_$(basename "$OUT")"
EXTRA_ARGS=""

if [ -n "$deviceinfo_bootimg_board" ]; then
    EXTRA_ARGS+=" --board $deviceinfo_bootimg_board"
fi

adjust_vendor_cmdline

"$MKBOOTIMG" --kernel "$KERNEL" --cmdline "$deviceinfo_kernel_cmdline" --header_version $deviceinfo_bootimg_header_version -o "$OUT" --os_version $deviceinfo_bootimg_os_version --os_patch_level $deviceinfo_bootimg_os_patch_level $EXTRA_ARGS
"$MKBOOTIMG" --ramdisk "$RAMDISK" --header_version $deviceinfo_bootimg_header_version -o "$INIT_BOOT_IMAGE"

if [ -n "$deviceinfo_bootimg_partition_size" ]; then
    avb_add_hash_footer "$OUT" "$deviceinfo_bootimg_partition_size"

    if [ -n "$deviceinfo_bootimg_append_vbmeta" ] && $deviceinfo_bootimg_append_vbmeta; then
        "$TMPDOWN/avb/avbtool" append_vbmeta_image --image "$OUT" --partition_size "$deviceinfo_bootimg_partition_size" --vbmeta_image "$TMPDOWN/vbmeta.img"
    fi
fi

avb_add_hash_footer "$INIT_BOOT_IMAGE" "${deviceinfo_init_boot_partition_size:-$((8*$((2**20))))}"
