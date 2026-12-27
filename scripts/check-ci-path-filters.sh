#!/usr/bin/env bash
# Fail when CI path filters omit inputs that nix flake check or the package build consume.
set -euo pipefail

if [ -f .github/workflows/ci.yml ]; then
  :
elif [ -f "$(dirname "${BASH_SOURCE[0]}")/../.github/workflows/ci.yml" ]; then
  cd "$(dirname "${BASH_SOURCE[0]}")/.."
else
  echo "run scripts/check-ci-path-filters.sh from the repository root" >&2
  exit 1
fi

ci_file=".github/workflows/ci.yml"
build_section="$(awk '
  $0 ~ /^            build:/ { in_build=1; next }
  in_build && $0 ~ /^            [a-z]/ { exit }
  in_build { print }
' "${ci_file}")"

if [ -z "${build_section}" ]; then
  echo "${ci_file} is missing the build path filter" >&2
  exit 1
fi

fail=0
require_build_path() {
  local path="$1"
  local line trimmed
  local found=0
  while IFS= read -r line; do
    trimmed="${line#"${line%%[![:space:]]*}"}"
    case "${trimmed}" in
      ''|\#*) continue ;;
    esac
    trimmed="${trimmed%%#*}"
    trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
    if [ "${trimmed}" = "- '${path}'" ]; then
      found=1
      break
    fi
  done <<<"${build_section}"
  if [ "${found}" -ne 1 ]; then
    echo "build filter is missing active entry ${path}" >&2
    fail=1
  fi
}

require_build_path 'src/**'
require_build_path 'tests/**'
require_build_path 'scripts/**'
require_build_path 'Cargo.toml'
require_build_path 'Cargo.lock'
require_build_path 'mbt/Cargo.toml'
require_build_path 'flake.nix'
require_build_path 'flake.lock'
require_build_path 'rust-toolchain.toml'
require_build_path 'VOICEVOX.md'
require_build_path '.github/workflows/ci.yml'

if [ "${fail}" -ne 0 ]; then
  echo "CI path filters omit inputs that flake check or the package build consume" >&2
  exit 1
fi

echo "CI build path filter covers flake-check and package inputs"
