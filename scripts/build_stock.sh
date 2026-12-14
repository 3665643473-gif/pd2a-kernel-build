#!/usr/bin/env bash
set -Eeuo pipefail

EXPECTED_SOURCE_COMMIT="6efebf1322d6e6bedae2eb867caecdcf4474bc27"
EXPECTED_CONFIG_SHA256="b1817983792a6a63d0118e02a4d67115b17394242e73c1f630df2ef1fb0163cb"
EXPECTED_SYMVERS_SHA256="9beb911d36b2dee59282430b5ad64fad4bc8376cd007c69863ea436da4f73b59"
EXPECTED_STOCK_IMAGE_SHA256="f3b90f7cfa0495bdd647262c840c683b66f4c65569fca9376c6d2851b8bb3154"
EXPECTED_RELEASE="5.10.198-android12-9-00019-g6efebf1322d6-ab11471183"
ORIGINAL_WHITELIST="/mnt/disks/build-disk/src/android/common-android12-5.10-2024-01/out/android12-5.10/common/abi_symbollist.raw"

REPO_ROOT="${GITHUB_WORKSPACE:?}"
AOSP="${RUNNER_TEMP:?}/pd2a-aosp"
WORK="${RUNNER_TEMP}/pd2a-work"
ARTIFACTS="$REPO_ROOT/artifacts"
KERNEL_OUT="$AOSP/out/android12-5.10/common"
DIST_DIR="$AOSP/out/android12-5.10/dist"
mkdir -p "$AOSP" "$WORK" "$ARTIFACTS"
exec > >(tee "$ARTIFACTS/build-console.log") 2>&1

echo "== PD2A stock-only GKI baseline build =="
echo "No KernelSU, SUSFS, boot image, signing, or flashing steps are present."
df -h

# Fetch and verify the independent, official 7,100-symbol CRC baseline first.
python3 "$REPO_ROOT/scripts/fetch_ci_artifact.py" \
  "https://ci.android.com/builds/submitted/11471183/kernel_aarch64/latest/vmlinux.symvers" \
  "$ARTIFACTS/vmlinux.symvers" \
  --sha256 "$EXPECTED_SYMVERS_SHA256"

cd "$AOSP"
repo init --depth=1 -u https://android.googlesource.com/kernel/manifest \
  -b common-android12-5.10-2024-01

# The historical manifest still names the now-deleted common branch
# android12-5.10-2024-01. Override only that project with the exact verified
# source commit; keep all build tools and prebuilts at their manifest versions.
mkdir -p .repo/local_manifests
cat > .repo/local_manifests/pd2a-pin.xml <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<manifest>
  <remove-project name="kernel/common" />
  <project path="common" name="kernel/common"
    revision="$EXPECTED_SOURCE_COMMIT" />
</manifest>
EOF
cp .repo/local_manifests/pd2a-pin.xml "$ARTIFACTS/common-pin-manifest.xml"

sync_projects=(
  build
  common
  prebuilts-master/clang/host/linux-x86
  prebuilts/gcc/linux-x86/host/x86_64-linux-glibc2.17-4.8
  prebuilts/build-tools
  prebuilts/kernel-build-tools
)
# Shallow history is selected by repo init --depth=1 above. repo sync 2.74
# does not expose its own --depth option, so do not pass it here.
if ! repo sync -c --no-tags --no-clone-bundle -j4 "${sync_projects[@]}"; then
  echo "Initial repo sync failed; retrying once after a short delay."
  sleep 15
  repo sync -c --no-tags --no-clone-bundle -j4 "${sync_projects[@]}"
fi

SOURCE_COMMIT="$(git -C common rev-parse HEAD)"
[[ "$SOURCE_COMMIT" == "$EXPECTED_SOURCE_COMMIT" ]] || {
  echo "Unexpected kernel/common commit: $SOURCE_COMMIT" >&2
  exit 1
}
CLANG_DIR="$AOSP/prebuilts-master/clang/host/linux-x86/clang-r416183b"
[[ -x "$CLANG_DIR/bin/clang" && -x "$CLANG_DIR/bin/ld.lld" ]]
export PATH="$CLANG_DIR/bin:$PATH"
clang --version | tee "$ARTIFACTS/toolchain-version.txt"
ld.lld --version | tee -a "$ARTIFACTS/toolchain-version.txt"
grep -q "r416183b" "$ARTIFACTS/toolchain-version.txt"
grep -q "clang version 12.0.5" "$ARTIFACTS/toolchain-version.txt"

{
  echo "source_commit=$SOURCE_COMMIT"
  echo "manifest_branch=common-android12-5.10-2024-01"
  echo "source_archive_equivalent=https://android.googlesource.com/kernel/common/+archive/6efebf1322d6.tar.gz"
  echo "official_ci_build=11471183"
  echo "expected_release=$EXPECTED_RELEASE"
  echo "build_mode=stock"
} > "$ARTIFACTS/source-info.txt"

# Generate the official combined KMI list and raw whitelist without disabling trimming.
(
  cd "$AOSP"
  # AOSP build configs optionally append to unset variables such as KCFLAGS.
  # They are not nounset-clean; keep this compatibility exception local to
  # config loading/symbol-list generation, without changing any build gate.
  set +u
  export ROOT_DIR="$AOSP" KERNEL_DIR=common
  source common/build.config.gki.aarch64
  ./build/copy_symbols.sh "$WORK/abi_symbollist" "$AOSP/common" \
    "$KMI_SYMBOL_LIST" $ADDITIONAL_KMI_SYMBOL_LISTS
)
"$AOSP/build/abi/flatten_symbol_list" < "$WORK/abi_symbollist" > "$WORK/abi_symbollist.raw"
[[ -s "$WORK/abi_symbollist.raw" ]]
sudo mkdir -p "$(dirname "$ORIGINAL_WHITELIST")"
sudo chown -R "$(id -u):$(id -g)" /mnt/disks
cp "$WORK/abi_symbollist.raw" "$ORIGINAL_WHITELIST"
cp "$WORK/abi_symbollist.raw" "$ARTIFACTS/abi_symbollist.raw"
cp "$WORK/abi_symbollist" "$ARTIFACTS/abi_symbollist"

# Freeze the original CI SCM suffix while retaining CONFIG_LOCALVERSION_AUTO=y.
printf '%s\n' '-00019-g6efebf1322d6-ab11471183' > "$AOSP/common/.scmversion"

export ARCH=arm64 LLVM=1 LLVM_IAS=1
# Match build.config.aarch64. In this kernel, Clang's Kconfig target flags
# are derived from CROSS_COMPILE. Without it, feature probes can target the
# x86-64 host and incorrectly discard PAC/BTI/MTE/LTO/CFI/SCS/KASAN_HW_TAGS.
export CROSS_COMPILE=aarch64-linux-gnu-
export CROSS_COMPILE_COMPAT=arm-linux-gnueabi-
export SOURCE_DATE_EPOCH=1708377642
export KBUILD_BUILD_TIMESTAMP='Mon Feb 19 21:20:42 UTC 2024'
export KBUILD_BUILD_USER=build-user
export KBUILD_BUILD_HOST=build-host
export KBUILD_BUILD_VERSION=1

# Regenerate the stock configuration, restore its original whitelist path, and
# require the result to be byte-identical to the user's verified PD2A config.
make -C "$AOSP/common" O="$KERNEL_OUT" ARCH=arm64 LLVM=1 LLVM_IAS=1 gki_defconfig
cp "$KERNEL_OUT/.config" "$ARTIFACTS/generated-defconfig.config"
"$AOSP/common/scripts/config" --file "$KERNEL_OUT/.config" \
  -d UNUSED_SYMBOLS \
  -e TRIM_UNUSED_KSYMS \
  --set-str UNUSED_KSYMS_WHITELIST "$ORIGINAL_WHITELIST"
cp "$KERNEL_OUT/.config" "$ARTIFACTS/pre-olddefconfig.config"
make -C "$AOSP/common" O="$KERNEL_OUT" ARCH=arm64 LLVM=1 LLVM_IAS=1 olddefconfig
ACTUAL_CONFIG_SHA256="$(sha256sum "$KERNEL_OUT/.config" | awk '{print $1}')"
cp "$KERNEL_OUT/.config" "$ARTIFACTS/verified-input.config"
[[ "$ACTUAL_CONFIG_SHA256" == "$EXPECTED_CONFIG_SHA256" ]] || {
  echo "Generated config differs from the verified PD2A config: $ACTUAL_CONFIG_SHA256" >&2
  exit 1
}

cat > "$AOSP/common/build.config.pd2a.aarch64" <<'EOF'
. ${ROOT_DIR}/${KERNEL_DIR}/build.config.gki.aarch64
# The verified full .config and raw whitelist already exist. Do not replace
# them, do not change their paths, and do not run gki_defconfig/check_defconfig.
SKIP_DEFCONFIG=1
SKIP_MRPROPER=1
POST_DEFCONFIG_CMDS=""
TRIM_NONLISTED_KMI=0
KMI_SYMBOL_LIST_STRICT_MODE=0
SKIP_EXT_MODULES=1
SKIP_CP_KERNEL_HDR=1
EOF

# Official build.sh still builds Image.lz4/modules and checks modules.order.
# Independent config and full CRC checks below provide the additional gates.
BUILD_CONFIG=common/build.config.pd2a.aarch64 \
OUT_DIR="$AOSP/out/android12-5.10" \
DIST_DIR="$DIST_DIR" \
  ./build/build.sh -j"$(nproc)"

ACTUAL_RELEASE="$(cat "$KERNEL_OUT/include/config/kernel.release")"
[[ "$ACTUAL_RELEASE" == "$EXPECTED_RELEASE" ]] || {
  echo "Kernel release mismatch: expected $EXPECTED_RELEASE, got $ACTUAL_RELEASE" >&2
  exit 1
}

python3 "$REPO_ROOT/scripts/check_config.py" \
  "$ARTIFACTS/verified-input.config" "$KERNEL_OUT/.config" \
  --report "$ARTIFACTS/config-check.txt"
python3 "$REPO_ROOT/scripts/check_abi.py" \
  "$ARTIFACTS/vmlinux.symvers" "$KERNEL_OUT/Module.symvers" \
  --json "$ARTIFACTS/abi-report.json" \
  --text "$ARTIFACTS/abi-report.txt"

for required in \
  "$KERNEL_OUT/arch/arm64/boot/Image" \
  "$KERNEL_OUT/Module.symvers" \
  "$KERNEL_OUT/.config" \
  "$KERNEL_OUT/include/config/kernel.release"; do
  [[ -s "$required" ]]
done
cp "$KERNEL_OUT/arch/arm64/boot/Image" "$ARTIFACTS/Image"
cp "$KERNEL_OUT/Module.symvers" "$ARTIFACTS/Module.symvers"
cp "$KERNEL_OUT/.config" "$ARTIFACTS/built.config"
cp "$KERNEL_OUT/include/config/kernel.release" "$ARTIFACTS/kernel.release"
if [[ -f "$DIST_DIR/Image.lz4" ]]; then
  cp "$DIST_DIR/Image.lz4" "$ARTIFACTS/Image.lz4"
fi

ACTUAL_IMAGE_SHA256="$(sha256sum "$ARTIFACTS/Image" | awk '{print $1}')"
if [[ "$ACTUAL_IMAGE_SHA256" == "$EXPECTED_STOCK_IMAGE_SHA256" ]]; then
  BYTE_IDENTICAL=yes
else
  BYTE_IDENTICAL=no
fi
{
  echo "expected_stock_sha256=$EXPECTED_STOCK_IMAGE_SHA256"
  echo "actual_sha256=$ACTUAL_IMAGE_SHA256"
  echo "byte_identical=$BYTE_IDENTICAL"
  echo "Note: an Image hash difference alone is not an ABI failure; config and ABI gates must pass."
} > "$ARTIFACTS/image-comparison.txt"

(
  cd "$ARTIFACTS"
  find . -maxdepth 1 -type f ! -name sha256sums.txt -print0 \
    | sort -z | xargs -0 sha256sum > sha256sums.txt
)
echo "Stock baseline build and all mandatory ABI/config checks passed."
