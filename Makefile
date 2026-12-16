.PHONY: build test bench format install install-check owner-check
build:
	./scripts/build.sh

# Installation is always separate from compiling or testing. No force option.
owner-check:
	python3 scripts/check-owner.py

install-check:
	python3 scripts/install_guard.py

install:
	python3 scripts/install_guard.py --apply

test:
	python3 scripts/check-install.py
	python3 scripts/check-permissions.py
	python3 scripts/check-evidence.py
	swift build --product EMV
	swift run Checks
	python3 scripts/check-network.py
	.build/debug/EMV --bench

bench: build
	.build/release/EMV --bench

format:
	xcrun swift-format format --in-place --recursive Package.swift Sources Tests scripts/icon.swift
