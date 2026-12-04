#!/usr/bin/env bash
# Roda os testes do núcleo (alinhador, detector de perguntas, parsers) só com swiftc.
# Num toolchain com SwiftPM funcionando, `swift test` roda os mesmos casos.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/tests"
mkdir -p "$OUT"
swiftc -O -swift-version 5 -parse-as-library -enable-testing -module-name PrompterCore \
    -emit-module -emit-module-path "$OUT/PrompterCore.swiftmodule" \
    -emit-library -static -o "$OUT/libPrompterCore.a" "$ROOT"/PrompterCore/*.swift
swiftc -O -swift-version 5 -I "$OUT" -L "$OUT" -lPrompterCore -module-name CoreTests \
    -o "$OUT/core-tests" "$ROOT/Tests/PrompterCoreTests/CoreCases.swift" "$ROOT/scripts/test-runner/main.swift"
"$OUT/core-tests"
