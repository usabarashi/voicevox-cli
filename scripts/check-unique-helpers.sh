#!/usr/bin/env bash
# Fail when copied helpers reappear instead of using the single owner.
set -euo pipefail

if [ -d src ]; then
  :
elif [ -d "$(dirname "${BASH_SOURCE[0]}")/../src" ]; then
  cd "$(dirname "${BASH_SOURCE[0]}")/.."
else
  echo "run scripts/check-unique-helpers.sh from the repository root" >&2
  exit 1
fi

fail=0
require_single_fn() {
  local name="$1"
  local owner="$2"
  local matches
  matches="$(grep -R --include='*.rs' -n "fn ${name}(" src || true)"
  local count
  count="$(printf '%s\n' "${matches}" | grep -c . || true)"
  if [ "${count}" -ne 1 ]; then
    echo "expected exactly one fn ${name}( in ${owner}, found ${count}:" >&2
    printf '%s\n' "${matches}" >&2
    fail=1
  elif ! printf '%s\n' "${matches}" | grep -Fq "${owner}:"; then
    echo "fn ${name}( must live in ${owner}, found:" >&2
    printf '%s\n' "${matches}" >&2
    fail=1
  fi
}

require_single_fn current_uid src/infrastructure/daemon/mod.rs
require_single_fn try_take_cancellation src/interface/synthesis/flow.rs

getuid_matches="$(grep -R --include='*.rs' -n 'libc::getuid' src || true)"
getuid_count="$(printf '%s\n' "${getuid_matches}" | grep -c . || true)"
if [ "${getuid_count}" -ne 1 ] || ! printf '%s\n' "${getuid_matches}" | grep -Fq 'src/infrastructure/daemon/mod.rs:'; then
  echo "libc::getuid must be called only from src/infrastructure/daemon/mod.rs:" >&2
  printf '%s\n' "${getuid_matches}" >&2
  fail=1
fi

if [ "${fail}" -ne 0 ]; then
  exit 1
fi

echo "shared helpers have a single owner"
