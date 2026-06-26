#!/bin/bash
set -ex

TMPDOWN=$(realpath $1)
KERNEL_OBJ=$(realpath $2)
OUT=$(realpath $3)
INSTALL_MOD_PATH="$(realpath $4)"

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

make_vendor_ramdisk
detect_dtb

MKBOOTIMG="$TMPDOWN/android_system_tools_mkbootimg/mkbootimg.py"
EXTRA_VENDOR_ARGS=""
EXTRA_VENDOR_KERNEL_ARGS=""

EXTRA_VENDOR_ARGS+=" --base $deviceinfo_flash_offset_base --kernel_offset $deviceinfo_flash_offset_kernel --ramdisk_offset $deviceinfo_flash_offset_ramdisk --tags_offset $deviceinfo_flash_offset_tags --pagesize $deviceinfo_flash_pagesize --dtb_offset $deviceinfo_flash_offset_dtb"
EXTRA_VENDOR_KERNEL_ARGS+=" --dtb $DTB"

if [ "$deviceinfo_bootimg_header_version" -eq 4 ]; then
    if [ -n "$deviceinfo_vendor_bootconfig_path" ]; then
        EXTRA_VENDOR_ARGS+=" --vendor_bootconfig ${HERE}/$deviceinfo_vendor_bootconfig_path"
    fi
fi

adjust_vendor_cmdline

VENDOR_RAMDISK_ARGS=()
if [ -n "$VENDOR_RAMDISK" ]; then
    if [ "$deviceinfo_bootimg_header_version" -eq 3 ]; then
        VENDOR_RAMDISK_ARGS=(--vendor_ramdisk "$VENDOR_RAMDISK")
    else
        VENDOR_RAMDISK_ARGS=(--ramdisk_type platform --ramdisk_name '' --vendor_ramdisk_fragment "$VENDOR_RAMDISK")
    fi
fi
if [ -e "$RECOVERY_RAMDISK" ] && [ "$deviceinfo_bootimg_has_init_boot_partition" = "true" ]; then
    VENDOR_RAMDISK_ARGS+=(--ramdisk_type recovery --ramdisk_name 'recovery' --vendor_ramdisk_fragment "$RECOVERY_RAMDISK")
fi
if [ ${#VENDOR_RAMDISK_ARGS[@]} -ge 1 ]; then
    [ "$deviceinfo_bootimg_has_vendor_kernel_boot_partition" != "true" ] && VENDOR_RAMDISK_ARGS+=($EXTRA_VENDOR_KERNEL_ARGS)
    VENDOR_BOOT_IMAGE="$(dirname "$OUT")/vendor_$(basename "$OUT")"
    "$MKBOOTIMG" "${VENDOR_RAMDISK_ARGS[@]}" --vendor_cmdline "$deviceinfo_kernel_vendor_cmdline" --header_version $deviceinfo_bootimg_header_version --vendor_boot "$VENDOR_BOOT_IMAGE" $EXTRA_VENDOR_ARGS
    avb_add_hash_footer "$VENDOR_BOOT_IMAGE" "$deviceinfo_vendor_boot_partition_size"
fi
