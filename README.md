# PD2A kernel build

This repository currently contains one manually triggered GitHub Actions workflow: **stock-build**.

It builds only the unmodified Android GKI baseline corresponding to the PD2A stock kernel. It does **not** integrate KernelSU or SUSFS, repack `boot.img`, sign images, create releases, or flash a device.

## Run from a phone browser

1. Open **Actions → stock-build**.
2. Select **Run workflow**, keep branch `main`, and confirm.
3. Open the running job to view logs.
4. When it finishes, download the `pd2a-stock-<run-id>` artifact from the run summary.

The artifact is retained for 14 days. A failed job can still upload `build-console.log` and intermediate diagnostics.

## Fixed inputs

- `kernel/common`: commit beginning `6efebf1322d6`
- Manifest: `common-android12-5.10-2024-01`
- Toolchain: Android Clang/LLD `r416183b`, Clang 12.0.5
- Official Android CI baseline: build `11471183`
- Expected release: `5.10.198-android12-9-00019-g6efebf1322d6-ab11471183`
- Verified stock config SHA-256: `b1817983792a6a63d0118e02a4d67115b17394242e73c1f630df2ef1fb0163cb`
- Official `vmlinux.symvers` SHA-256: `9beb911d36b2dee59282430b5ad64fad4bc8376cd007c69863ea436da4f73b59`

The workflow regenerates the stock configuration from the pinned source, restores its original KMI whitelist path, and refuses to compile unless the resulting `.config` has the verified PD2A configuration hash. The official KMI lists generate `abi_symbollist.raw`; `CONFIG_TRIM_UNUSED_KSYMS` remains enabled.

## Mandatory checks

- Source commit and compiler version match.
- Full generated input configuration matches the verified PD2A configuration byte-for-byte.
- Final configuration has no unexpected value changes.
- LTO, CFI, shadow call stack, BTI, WERROR, MODVERSIONS, SELinux, and symbol trimming remain enabled.
- Kernel release matches exactly.
- All 7,100 baseline vmlinux symbols are checked for:
  - missing symbols or moves away from `vmlinux`;
  - CRC changes;
  - export-type changes;
  - namespace changes;
  - additional vmlinux exports.

Any mandatory check failure makes the Action fail. A raw `Image` hash difference is reported separately and is not, by itself, treated as an ABI failure.

## Outputs

On success, the artifact includes `Image`, optionally `Image.lz4`, `Module.symvers`, `built.config`, `kernel.release`, the official baseline symbol table, generated KMI lists, ABI/config reports, source/toolchain metadata, hashes, and logs. The large `vmlinux` is not uploaded.

