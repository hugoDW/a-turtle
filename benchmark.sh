#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/modules
sources="${1:-Sources}"
files=("$sources"/{AppCatalog,FolderSearch,Launcher,Pins,Search,Pixel,Views}.swift)
if [[ -f "$sources/Clipboard.swift" ]]; then
    files+=(-D CLIPBOARD "$sources"/{Clipboard,ClipboardView}.swift)
fi
if grep -q 'func refreshed(' "$sources/AppCatalog.swift"; then files+=(-D CATALOG_REFRESH); fi
swiftc -O -whole-module-optimization -target "$(uname -m)-apple-macosx14.0" -module-cache-path .build/modules \
    "${files[@]}" Benchmarks/main.swift -o .build/benchmark
.build/benchmark
