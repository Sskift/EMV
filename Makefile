.PHONY: build test bench format install install-check
build:
	./scripts/build.sh

# Installation is always separate from compiling or testing. No force option.
install-check:
	python3 scripts/install_guard.py

install:
	python3 scripts/install_guard.py --apply

test:
	python3 scripts/check-install.py
	python3 scripts/check-permissions.py
	swift build --product EMV
	swift run Checks
	python3 scripts/check-network.py
	.build/debug/EMV --bench

bench: build
	dist/EMV.app/Contents/MacOS/EMV --bench

format:
	xcrun swift-format format --in-place --recursive Package.swift Sources Tests scripts/icon.swift
