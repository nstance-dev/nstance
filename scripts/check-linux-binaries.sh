#!/usr/bin/env bash
# Nstance <https://nstance.dev>
# Copyright The Nstance Authors
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail

# Check prebuilt artifacts before packaging, without executing foreign binaries.
for binary in "$@"; do
  headers=$(readelf --program-headers --wide "$binary")
  libraries=$(readelf --dynamic --wide "$binary")
  case "$binary" in
    */nstance-server)
      grep -Eq '/lib(64)?/ld-linux-(x86-64|aarch64)\.so\.[12]' <<< "$headers"
      # SQLite is compiled in; only glibc and its loader may be needed at runtime.
      if grep NEEDED <<< "$libraries" | grep -Ev '\[(libc\.so\.6|ld-linux-x86-64\.so\.2|ld-linux-aarch64\.so\.1)\]'; then
        echo "Unexpected runtime library: $binary" >&2
        exit 1
      fi
      versions=$(readelf --version-info "$binary" | grep -oE 'GLIBC_[0-9]+\.[0-9]+')
      maximum=$(printf '%s\nGLIBC_2.36\n' "$versions" | sort -Vu | tail -1)
      if [ "$maximum" != GLIBC_2.36 ]; then
        echo "$binary requires $maximum; supported baseline is GLIBC_2.36" >&2
        exit 1
      fi
      ;;
    *)
      if grep -Eq 'INTERP' <<< "$headers" || grep -q NEEDED <<< "$libraries"; then
        echo "Expected a static Go binary: $binary" >&2
        exit 1
      fi
      ;;
  esac
  echo "Verified Linux linkage: $binary"
done
