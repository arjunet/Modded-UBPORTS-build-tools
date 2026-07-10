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
make_recovery_ramdisk_fragment

detect_kernel_image_type
detect_dtb

MKBOOTIMG="$TMPDOWN/android_system_tools_mkbootimg/mkbootimg.py"
RECOVERY="$(dirname "$OUT")/recovery.img"
EXTRA_ARGS=""

if [ "$deviceinfo_bootimg_header_version" -ge 2 ]; then
    EXTRA_ARGS+=" --header_version 2 --dtb $DTB --dtb_offset $deviceinfo_flash_offset_dtb"
fi

if [ "$deviceinfo_bootimg_header_version" -eq 0 ] && [ -n "$DT" ]; then
    EXTRA_ARGS+=" --header_version 0 --dt $DT"
fi

if [ -n "$DTBO" ]; then
    EXTRA_ARGS+=" --recovery_dtbo $DTBO"
fi

"$MKBOOTIMG" --kernel "$KERNEL" --ramdisk "$RECOVERY_RAMDISK" --base $deviceinfo_flash_offset_base --kernel_offset $deviceinfo_flash_offset_kernel --ramdisk_offset $deviceinfo_flash_offset_ramdisk --second_offset $deviceinfo_flash_offset_second --tags_offset $deviceinfo_flash_offset_tags --pagesize $deviceinfo_flash_pagesize --cmdline "$deviceinfo_kernel_cmdline" -o "$RECOVERY" --os_version $deviceinfo_bootimg_os_version --os_patch_level $deviceinfo_bootimg_os_patch_level $EXTRA_ARGS
avb_add_hash_footer "$RECOVERY" "$deviceinfo_recovery_partition_size"
