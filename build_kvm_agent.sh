#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
TARGET="${1:-}"
OUT_DIR="$ROOT/build/agent"
SRC="$ROOT/kvm_virtualhere_agent.rs"

mkdir -p "$OUT_DIR"

if [[ -n "$TARGET" ]]; then
  SUFFIX=""
  if [[ "$TARGET" == *windows* ]]; then
    SUFFIX=".exe"
  fi
  rustc --edition=2021 -O --target "$TARGET" "$SRC" -o "$OUT_DIR/kvm_virtualhere_agent-$TARGET$SUFFIX"
  ls -lh "$OUT_DIR/kvm_virtualhere_agent-$TARGET$SUFFIX"
else
  SUFFIX=""
  if [[ "$(uname -s)" == MINGW* || "$(uname -s)" == MSYS* || "$(uname -s)" == CYGWIN* ]]; then
    SUFFIX=".exe"
  fi
  rustc --edition=2021 -O "$SRC" -o "$OUT_DIR/kvm_virtualhere_agent$SUFFIX"
  ls -lh "$OUT_DIR/kvm_virtualhere_agent$SUFFIX"
fi
