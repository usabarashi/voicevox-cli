#!/usr/bin/env bash
# Fail when Cargo rust-version, flake.nix, or CI drift from rust-toolchain.toml.
set -euo pipefail

if [ -f rust-toolchain.toml ]; then
  :
elif [ -f "$(dirname "${BASH_SOURCE[0]}")/../rust-toolchain.toml" ]; then
  cd "$(dirname "${BASH_SOURCE[0]}")/.."
else
  echo "run scripts/check-rust-version.sh from the repository root" >&2
  exit 1
fi

channel="$(sed -n 's/^channel = "\(.*\)"$/\1/p' rust-toolchain.toml)"
if [ -z "${channel}" ]; then
  echo "rust-toolchain.toml is missing toolchain.channel" >&2
  exit 1
fi

fail=0
check_rust_version() {
  local file="$1"
  local version
  version="$(sed -n 's/^rust-version = "\(.*\)"$/\1/p' "${file}")"
  if [ "${version}" != "${channel}" ]; then
    echo "${file} rust-version is '${version}', expected '${channel}' from rust-toolchain.toml" >&2
    fail=1
  fi
}

check_rust_version Cargo.toml
check_rust_version mbt/Cargo.toml

if ! grep -q 'rust-toolchain.toml' flake.nix; then
  echo "flake.nix must read rust-toolchain.toml so Nix builds use the same Rust channel" >&2
  fail=1
fi

if ! grep -q "rust-toolchain.toml" .github/workflows/ci.yml; then
  echo ".github/workflows/ci.yml must run Build & Test when rust-toolchain.toml changes" >&2
  fail=1
fi

if [ "${fail}" -ne 0 ]; then
  exit 1
fi

echo "rust-version, flake.nix, and CI match rust-toolchain.toml channel ${channel}"
