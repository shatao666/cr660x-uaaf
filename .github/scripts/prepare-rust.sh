#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (C) 2026 VIKINGYFY

set -euo pipefail

RUST_FEED="$PWD/feeds/packages/lang/rust"
RUST_MAKEFILE="$RUST_FEED/Makefile"
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPORT_DIR="${GITHUB_WORKSPACE:-$PWD}/build-reports"
mkdir -p "$REPORT_DIR"

# Ask the feed for its target triple so CI and OpenWrt use the same mapping.
RUST_TARGET=$(make --no-print-directory -s -f - TOPDIR="$PWD" ci-rust-target <<'MAKE'
include $(TOPDIR)/rules.mk
include $(TOPDIR)/feeds/packages/lang/rust/rust-values.mk
.PHONY: ci-rust-target
ci-rust-target:
	@printf '%s\n' '$(RUSTC_TARGET_ARCH)'
MAKE
)
# ── mipsel/mips 上 Rust 没有预编译 std（Tier 3 目标）──────
# rustup target add mipsel-unknown-linux-musl 会直接报
#   "has no prebuilt artifacts available for target"
# 所以在这里提前判断：目标不受支持就跳过，不要中断整个编译。
# 需要 UA 改写功能的，改用 C 版 ua2f（feeds 里有，mipsel 可用）。
case "$RUST_TARGET" in
	mipsel-*|mips-*|mips64*)
		echo "::warning::Rust target '$RUST_TARGET' has no prebuilt std (Tier 3); skipping Rust toolchain setup. Use the C implementation (ua2f) instead of ua2f-rs on this architecture."
		printf 'Rust target: %s\nSkipped: no prebuilt std for this Tier 3 target.\nUse ua2f (C) instead of ua2f-rs.\n' "$RUST_TARGET" >> "$REPORT_DIR/rust-toolchain.txt"
		exit 0
		;;
esac

RUSTUP_BIN=$(command -v rustup || true)
if [ -z "$RUSTUP_BIN" ]; then
	for candidate in "$HOME/.cargo/bin/rustup" /usr/bin/rustup; do
		if [ -x "$candidate" ]; then RUSTUP_BIN=$candidate; break; fi
	done
fi
if [ -z "$RUSTUP_BIN" ]; then
	echo "rustup is missing from the GitHub runner" >&2
	exit 1
fi
PATH="$(dirname "$RUSTUP_BIN"):$PATH"
export PATH
RUST_TOOLCHAIN=$(rustup show active-toolchain | awk '{print $1}')
printf 'Rust toolchain: %s\nRust target: %s\n' "$RUST_TOOLCHAIN" "$RUST_TARGET" | tee "$REPORT_DIR/rust-toolchain.txt"

rustup target add --toolchain "$RUST_TOOLCHAIN" "$RUST_TARGET"
RUST_ROOT=$(rustup run "$RUST_TOOLCHAIN" rustc --print sysroot)
test -d "$RUST_ROOT/lib/rustlib/$RUST_TARGET/lib"
for tool in cargo rustc rustdoc; do
	test -x "$RUST_ROOT/bin/$tool"
done

# Replace the source bootstrap before OpenWrt expands its host build rules.
{
	printf 'CI_RUST_ROOT:=%s\n' "$RUST_ROOT"
	cat "$SCRIPT_DIR/rust-prebuilt.mk"
} > "$RUST_FEED/ci-prebuilt.mk"
# shellcheck disable=SC2016 # Match the literal Make expression.
sed -i '/^include \.\/ci-prebuilt.mk$/d; /^$(eval $(call HostBuild))$/i include ./ci-prebuilt.mk' "$RUST_MAKEFILE"
grep -Fxq 'include ./ci-prebuilt.mk' "$RUST_MAKEFILE"

# Refresh host/bin symlinks directly as well so restored build caches stay valid across runner updates.
if [ -d ./staging_dir/host/bin ]; then
	ln -sfn "$RUST_ROOT/bin/cargo" ./staging_dir/host/bin/cargo
	ln -sfn "$RUST_ROOT/bin/rustc" ./staging_dir/host/bin/rustc
	ln -sfn "$RUST_ROOT/bin/rustdoc" ./staging_dir/host/bin/rustdoc
fi

"$RUST_ROOT/bin/rustc" --version | tee -a "$REPORT_DIR/rust-toolchain.txt"
echo "Using runner Rust $RUST_TOOLCHAIN for $RUST_TARGET" | tee -a "$REPORT_DIR/rust-toolchain.txt"
sha256sum "$RUST_MAKEFILE" >> "$REPORT_DIR/rust-toolchain.txt"
