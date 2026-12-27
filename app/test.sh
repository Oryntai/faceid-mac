#!/bin/zsh
# Тесты решения «открывать или нет» на придуманных и настоящих кадрах.
set -euo pipefail
cd "$(dirname "$0")"; mkdir -p build
swiftc -O -swift-version 5 -o build/tests Sources/Core/*.swift Tests/main.swift
build/tests .. 2> >(grep -v FBBA >&2)
