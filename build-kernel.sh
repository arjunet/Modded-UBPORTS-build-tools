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
    # Module trees may post-process their .ko files with these outside the
    # kbuild context, where LLVM=1 does not reach.
    export READELF=llvm-readelf OBJCOPY=llvm-objcopy STRIP=llvm-strip NM=llvm-nm
fi

# Extra kernel repos are checked out next to the kernel and the object dir,
# so their Makefiles reach each other with paths like $(OUT_DIR)/../<dir>.
export OUT_DIR="$OUT"

# Device-provided build environment, e.g. Kconfig prefixes or module knobs.
# Values must not contain spaces.
# shellcheck disable=SC2154
for kv in $deviceinfo_kernel_env; do
    export "${kv?}"
done

# Pins the kernel release string, which stock-style module paths depend on
# shellcheck disable=SC2154
[ -n "$deviceinfo_kernel_localversion" ] && export LOCALVERSION="$deviceinfo_kernel_localversion"

# Kconfig files from the extra repos, hooked in where the kernel sources
# "$(KCONFIG_EXT_PREFIX)Kconfig.ext"
# shellcheck disable=SC2154
if [ -n "$deviceinfo_kernel_kconfig_ext_files" ]; then
    mkdir -p "$OUT/kconfig_ext"
    : > "$OUT/kconfig_ext/Kconfig.ext"
    for f in $deviceinfo_kernel_kconfig_ext_files; do
        cat "$TMPDOWN/$f" >> "$OUT/kconfig_ext/Kconfig.ext"
    done
    KCONFIG_EXT_PREFIX="$(realpath "$OUT/kconfig_ext" --relative-to "$KERNEL_DIR")/"
    export KCONFIG_EXT_PREFIX
fi

cd "$KERNEL_DIR"
# A defconfig target, optionally followed by config fragments merged in the
# order given. A fragment is a name from arch/$ARCH/configs, or a path
# relative to $TMPDOWN when it contains a "/", so that extra repos can keep
# their fragments in their own tree.
set -- $deviceinfo_kernel_defconfig
make O="$OUT" $MAKEOPTS "$1"
shift
for frag in "$@"; do
    case "$frag" in
        */*) frag="$TMPDOWN/$frag" ;;
        *) frag="$KERNEL_DIR/arch/$ARCH/configs/$frag" ;;
    esac
    ./scripts/kconfig/merge_config.sh -m -O "$OUT" "$OUT/.config" "$frag"
    make O="$OUT" $MAKEOPTS olddefconfig
done
if ${MENUCONFIG:-false}; then
    make O="$OUT" $MAKEOPTS menuconfig
fi
make O="$OUT" $MAKEOPTS -j$(nproc --all)
# Compressed kernel images are not part of the default target
# shellcheck disable=SC2154
if [ -n "$deviceinfo_kernel_image_target" ]; then
    make O="$OUT" $MAKEOPTS -j"$(nproc --all)" "$deviceinfo_kernel_image_target"
fi

# Device trees kept outside the kernel tree, built with the kernel's dtstree
# override. The results are flattened into the standard boot/dts dir so that
# make-bootimage and make-dtboimage find them by name.
# shellcheck disable=SC2154
if [ -n "$deviceinfo_kernel_dtstree" ]; then
    # dt-bindings headers may include linux/kconfig.h, which needs the
    # generated autoconf.h from the object tree
    DTC_INCLUDE="$KERNEL_DIR/include $OUT/include"
    # shellcheck disable=SC2154
    for p in $deviceinfo_kernel_dtc_include; do
        DTC_INCLUDE+=" $TMPDOWN/$p"
    done
    export DTC_INCLUDE
    mkdir -p "$OUT/arch/$ARCH/boot/dts"
    # base SoC tree first, device tree last so it wins on name collisions
    for dtstree in $deviceinfo_kernel_dtstree; do
        make O="$OUT" $MAKEOPTS dtstree="$(realpath "$TMPDOWN/$dtstree" --relative-to "$KERNEL_DIR")" dtbs
        # -L: dts trees may reach sibling trees through symlinks
        find -L "$TMPDOWN/$dtstree" \( -name '*.dtb' -o -name '*.dtbo' \) \
            -exec cp -f {} "$OUT/arch/$ARCH/boot/dts/" \;
    done
fi
if [ "$deviceinfo_kernel_disable_modules" != "true" ]
then
    make O="$OUT" $MAKEOPTS INSTALL_MOD_STRIP=1 INSTALL_MOD_PATH="$INSTALL_MOD_PATH" modules_install

    # Module trees from the extra repos, each with its own kbuild Makefile.
    # They are listed unordered: the Makefiles already name the Module.symvers
    # they need, so the build order is derived from those references.
    # shellcheck disable=SC2154
    if [ -n "$deviceinfo_kernel_external_modules" ]; then
        SCRIPT_DIR="$(dirname "$(realpath "$0")")"
        ordered_modules="$(python3 "$SCRIPT_DIR/topo-sort-ext-modules.py" \
            "$TMPDOWN" $deviceinfo_kernel_external_modules)"
        for m in $ordered_modules; do
            # M has to stay relative: module Kbuild files refer to their own
            # sources as $(srctree)/$(src)/..., which only resolves when
            # KBUILD_EXTMOD is relative to both the object and the kernel dir.
            m_rel="$(realpath "$TMPDOWN/$m" --relative-to "$OUT")"
            make -C "$TMPDOWN/$m" M="$m_rel" O="$OUT" \
                KERNEL_SRC="$KERNEL_DIR" $MAKEOPTS -j"$(nproc --all)" modules
            make -C "$TMPDOWN/$m" M="$m_rel" O="$OUT" \
                KERNEL_SRC="$KERNEL_DIR" $MAKEOPTS \
                INSTALL_MOD_PATH="$INSTALL_MOD_PATH" INSTALL_MOD_DIR="extra/$m" \
                INSTALL_MOD_STRIP=1 \
                INSTALL_HDR_PATH="$OUT/uapi-headers/usr" \
                KERNEL_UAPI_HEADERS_DIR="$OUT/uapi-headers" \
                modules_install
        done
        depmod -b "$INSTALL_MOD_PATH" "$(cat "$OUT/include/config/kernel.release")"
    fi
fi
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
