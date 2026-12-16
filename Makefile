.PHONY: build test bench format
build:
	./scripts/build.sh

test:
	swift build --product EMV
	swift run Checks
	python3 scripts/check-network.py
	.build/debug/EMV --bench

bench: build
	dist/EMV.app/Contents/MacOS/EMV --bench

format:
	xcrun swift-format format --in-place --recursive Package.swift Sources Tests scripts/icon.swift
