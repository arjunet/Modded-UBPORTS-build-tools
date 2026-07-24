#!/bin/bash
set -ex

TMPDOWN=$1
INSTALL_MOD_PATH=$2
MENUCONFIG=$3
HERE=$(pwd)
source "${HERE}/deviceinfo"

KERNEL_DIR="${TMPDOWN}/$(basename "${deviceinfo_kernel_source}")"
KERNEL_DIR="${KERNEL_DIR%.git}"
OUT="${TMPDOWN}/KERNEL_OBJ"

mkdir -p "$OUT"

kernel_arch="${deviceinfo_kernel_arch:-$deviceinfo_arch}"

case "$kernel_arch" in
    aarch64) ARCH="arm64" ;;
    *) ARCH="$kernel_arch" ;;
esac

if [ -n "$deviceinfo_kernel_clang_compile" ] && $deviceinfo_kernel_clang_compile; then
    # Newer Android kernels no longer support setting CLANG_TRIPLE
    if grep -q CLANG_TRIPLE "$KERNEL_DIR/Makefile"; then
        : "${CLANG_TRIPLE:=${kernel_arch}-linux-gnu-}"
    else
        : "${CROSS_COMPILE:=${kernel_arch}-linux-gnu-}"
    fi
fi

: "${CROSS_COMPILE:=${kernel_arch}-linux-android-}"
# setlocalversion tacks -g<sha> or + onto the release when building from git,
# stock vendor blobs key on the exact 5.15.153 uname, so pin it empty
export LOCALVERSION=""
export ARCH CLANG_TRIPLE CROSS_COMPILE

if [ "$ARCH" == "arm64" ]; then
    : "${CROSS_COMPILE_ARM32:=arm-linux-androideabi-}"
    export CROSS_COMPILE_ARM32
fi
MAKEOPTS=""
if [ -n "$CC" ]; then
    MAKEOPTS="CC=$CC"
fi
if [ -n "$LD" ]; then
    MAKEOPTS+=" LD=$LD"
fi
if [ -n "$deviceinfo_kernel_llvm_compile" ] && $deviceinfo_kernel_llvm_compile; then
    MAKEOPTS+=" LLVM=1 LLVM_IAS=1"
     # Have host compiler use LLD and compiler-rt.
    export HOSTLDFLAGS="-fuse-ld=lld --rtlib=compiler-rt"
fi

cd "$KERNEL_DIR"
make O="$OUT" $MAKEOPTS $deviceinfo_kernel_defconfig
if ${MENUCONFIG:-false}; then
    make O="$OUT" $MAKEOPTS menuconfig
fi
make O="$OUT" $MAKEOPTS -j$(nproc --all)
if [ "$deviceinfo_kernel_disable_modules" != "true" ]
then
    make O="$OUT" $MAKEOPTS INSTALL_MOD_STRIP=1 INSTALL_MOD_PATH="$INSTALL_MOD_PATH" modules_install
fi

# Vendor kernel modules build
TARGET_KERNEL_EXT_MODULE_ROOT="${TMPDOWN}/vendor/qcom/opensource"
if [ -n "$deviceinfo_kernel_vendor_modules" ]; then
    MAKEOPTS+=" OUT=$OUT KERNEL_SRC=$KERNEL_DIR KERNEL_UAPI_HEADERS_DIR=$OUT "
fi

for module in $deviceinfo_kernel_vendor_modules; do
    module_abspath="$TARGET_KERNEL_EXT_MODULE_ROOT/$module"
    module_root="$TARGET_KERNEL_EXT_MODULE_ROOT/${module%/*}/"

    # Trees that don't read their config from the kernel .config need the
    # flags their Android.mk would pass through KBUILD_OPTIONS.
    module_opts=""
    module_symvers=""
    case "$module" in
        wlan/platform)
            module_opts="WLAN_PLATFORM_ROOT=$module_abspath
                CONFIG_CNSS_OUT_OF_TREE=y CONFIG_CNSS2=m CONFIG_CNSS2_QMI=y
                CONFIG_CNSS_QMI_SVC=m CONFIG_CNSS_PLAT_IPC_QMI_SVC=m
                CONFIG_CNSS_GENL=m CONFIG_WCNSS_MEM_PRE_ALLOC=m CONFIG_CNSS_UTILS=m
                CONFIG_CNSS2_SSR_DRIVER_DUMP=y
                CONFIG_CNSS_HW_SECURE_DISABLE=y
                $deviceinfo_kernel_wlan_platform_extra_opts"
            module_symvers="$TARGET_KERNEL_EXT_MODULE_ROOT/securemsm-kernel/Module.symvers"
            ;;
        wlan/qcacld-3.0)
            wlan_chip="${deviceinfo_kernel_wlan_chip:?deviceinfo_kernel_wlan_chip must name the qcacld profile (e.g. qca6490)}"
            # KCFLAGS: qcacld probes cfg80211 MLO backports behind
            # __ANDROID_COMMON_KERNEL__, normally set by build.config.common
            module_opts="KCFLAGS=-D__ANDROID_COMMON_KERNEL__
                WLAN_ROOT=$module_abspath WLAN_COMMON_ROOT=cmn
                WLAN_COMMON_INC=$module_abspath/cmn
                WLAN_FW_API=$module_root/fw-api
                WLAN_PROFILE=$wlan_chip MODNAME=$wlan_chip DEVNAME=$wlan_chip
                DYNAMIC_SINGLE_CHIP=$wlan_chip WLAN_CTRL_NAME=wlan
                CONFIG_QCA_CLD_WLAN=m CONFIG_CNSS_OUT_OF_TREE=y CONFIG_CNSS2=m
                CONFIG_CNSS2_QMI=y TARGET_BUILD_VARIANT=user"
            module_symvers="$TARGET_KERNEL_EXT_MODULE_ROOT/wlan/platform/Module.symvers"
            ;;
        bt-kernel)
            module_opts="BT_ROOT=$module_abspath
                CONFIG_MSM_BT_POWER=m CONFIG_BTFM_SLIM=m CONFIG_I2C_RTC6226_QCA=m
                CONFIG_BT_HW_SECURE_DISABLE=y"
            module_symvers="$TARGET_KERNEL_EXT_MODULE_ROOT/wlan/platform/Module.symvers $TARGET_KERNEL_EXT_MODULE_ROOT/securemsm-kernel/Module.symvers"
            ;;
        audio-kernel)
            # Samsung trees swap in per-board configs keyed on PROJECT_NAME
            module_opts="AUDIO_ROOT=$module_abspath MODNAME=audio_dlkm
                PROJECT_NAME=$deviceinfo_codename"
            module_symvers="$TARGET_KERNEL_EXT_MODULE_ROOT/mm-drivers/msm_ext_display/Module.symvers"
            ;;
        camera-kernel)
            # camera-kernel is one dir deep, so the generic CAMERA_KERNEL_ROOT
            # (parent) is wrong; point it at the tree. Its Kbuild pulls the
            # per-SoC conf via CONFIG_ARCH_KALAMA and the Samsung sensor set via
            # PROJECT_NAME, and includes kernel-private mm/slab.h through
            # -I$(KERNEL_ROOT). synx/ipclite/va_minidump/leds-qti-flash are
            # in-kernel, so only mmrm needs an extra symvers.
            module_opts="CAMERA_KERNEL_ROOT=$module_abspath
                KERNEL_ROOT=$KERNEL_DIR MODNAME=camera
                PROJECT_NAME=$deviceinfo_codename"
            module_symvers="$TARGET_KERNEL_EXT_MODULE_ROOT/mmrm-driver/Module.symvers"
            ;;
        eva-kernel)
            # eva provides /dev/cvp; the camera realtime pipeline's EVA nodes
            # fail pipeline finalization without it. Kbuild is unconditional
            # obj-m, keys the SoC off CONFIG_ARCH_KALAMA from the kernel
            # config, and only needs mmrm for cross-tree symbols.
            module_opts="EVA_ROOT=$module_abspath"
            module_symvers="$TARGET_KERNEL_EXT_MODULE_ROOT/mmrm-driver/Module.symvers"
            ;;
    esac

    make -C "$KERNEL_DIR" \
        O="$OUT" \
        $MAKEOPTS \
        LLVM=1 LLVM_IAS=1 \
        INSTALL_MOD_STRIP=1 \
        KERNEL_SRC="$KERNEL_DIR" \
        MMRM_ROOT="$module_root" \
        DISPLAY_ROOT="$module_root" \
        SSG_MODULE_ROOT="$module_root" \
        SYNC_FENCE_ROOT="$module_root" \
        MSM_HW_FENCE_ROOT="$module_root" \
        CAMERA_KERNEL_ROOT="$module_root" \
        MSM_EXT_DISPLAY_ROOT="$module_root" \
        ${module_symvers:+KBUILD_EXTRA_SYMBOLS="$module_symvers"} \
        $module_opts \
        M="$module_abspath"

    make -C "$KERNEL_DIR" \
        O="$OUT" \
        $MAKEOPTS \
        LLVM=1 LLVM_IAS=1 \
        INSTALL_MOD_STRIP=1 \
        INSTALL_MOD_PATH="$INSTALL_MOD_PATH" \
        KERNEL_SRC="$KERNEL_DIR" \
        MMRM_ROOT="$module_root" \
        DISPLAY_ROOT="$module_root" \
        SSG_MODULE_ROOT="$module_root" \
        SYNC_FENCE_ROOT="$module_root" \
        MSM_HW_FENCE_ROOT="$module_root" \
        CAMERA_KERNEL_ROOT="$module_root" \
        MSM_EXT_DISPLAY_ROOT="$module_root" \
        ${module_symvers:+KBUILD_EXTRA_SYMBOLS="$module_symvers"} \
        $module_opts \
        M="$module_abspath" \
        modules_install

    # Stock vendor_dlkm ships the qcacld module as qca_cld3_<chip>.ko
    if [ "$module" = "wlan/qcacld-3.0" ]; then
        for ko in "$INSTALL_MOD_PATH"/lib/modules/*/extra/"$wlan_chip".ko; do
            mv "$ko" "${ko%"$wlan_chip".ko}qca_cld3_$wlan_chip.ko"
        done
    fi
done

ls "$OUT/arch/$ARCH/boot/"*Image*

if [ -n "$deviceinfo_kernel_apply_overlay" ] && $deviceinfo_kernel_apply_overlay; then
    ${TMPDOWN}/ufdt_apply_overlay "$OUT/arch/arm64/boot/dts/qcom/${deviceinfo_kernel_appended_dtb}.dtb" \
        "$OUT/arch/arm64/boot/dts/qcom/${deviceinfo_kernel_dtb_overlay}.dtbo" \
        "$OUT/arch/arm64/boot/dts/qcom/${deviceinfo_kernel_dtb_overlay}-merged.dtb"
    cat "$OUT/arch/$ARCH/boot/Image.gz" \
        "$OUT/arch/arm64/boot/dts/qcom/${deviceinfo_kernel_dtb_overlay}-merged.dtb" > "$OUT/arch/$ARCH/boot/Image.gz-dtb"
fi

if [ -n "$deviceinfo_use_overlaystore" ]; then
    # Config this directory in the overlay store to override (i.e. bind-mount)
    # the whole directory. Rootfs won't ship any device-specific kernel module.
    touch "${INSTALL_MOD_PATH}/lib/modules/.halium-override-dir"
fi
