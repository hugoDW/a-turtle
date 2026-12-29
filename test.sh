#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/modules
swiftc -module-cache-path .build/modules Sources/{AppCatalog,Clipboard,ClipboardView,FolderSearch,Launcher,Pins,Search,Pixel,Views}.swift Tests/main.swift -o .build/tests
.build/tests "$@"
