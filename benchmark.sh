#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/modules
sources="${1:-Sources}"
swiftc -O -target "$(uname -m)-apple-macosx14.0" -module-cache-path .build/modules \
    "$sources"/{AppCatalog,FolderSearch,Launcher,Pins,Search,Pixel,Views}.swift \
    Benchmarks/main.swift -o .build/benchmark
.build/benchmark
