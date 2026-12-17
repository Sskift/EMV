.PHONY: build test bench format install install-check owner-check test-viewer report audit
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

report:
	python3 scripts/build_report.py $(if $(SAMPLES),--samples "$(SAMPLES)") dist/report.html

test-viewer: report
	mkdir -p .build
	swiftc -parse-as-library scripts/check-viewer.swift -o .build/check-viewer
	.build/check-viewer dist/report.html

audit:
	python3 scripts/check-replays.py $(if $(SAMPLES),--samples "$(SAMPLES)")

# Standalone test tools. No keychain, AX access, network calls or app install.
.PHONY: view-bench trial-bench test-views sweep-turns
BENCH_FLAGS = -parse-as-library -O -I .build/release/Modules .build/release/VoiceCore.build/*.swift.o

view-bench:
	swift build --target VoiceCore -c release
	swiftc $(BENCH_FLAGS) scripts/view-bench.swift -o .build/view-bench

trial-bench: view-bench
	swiftc $(BENCH_FLAGS) -D CLOUD_TRIAL scripts/view-bench.swift scripts/cloud-trial.swift -o .build/cloud-trial

sweep-turns: view-bench
	swiftc $(BENCH_FLAGS) scripts/sweep-turns.swift -o .build/sweep-turns
	swiftc $(BENCH_FLAGS) scripts/noise-turns.swift -o .build/noise-turns

.PHONY: pair-plan trace-trigger dispatch-cost

pair-plan: view-bench
	swiftc $(BENCH_FLAGS) scripts/pair-plan.swift -o .build/pair-plan

trace-trigger: view-bench
	swiftc $(BENCH_FLAGS) scripts/trace-trigger.swift -o .build/trace-trigger

dispatch-cost: view-bench
	swiftc $(BENCH_FLAGS) scripts/dispatch-cost.swift -o .build/dispatch-cost
	swiftc $(BENCH_FLAGS) scripts/label-cost.swift -o .build/label-cost
	.build/dispatch-cost
	.build/label-cost

test-views: trial-bench sweep-turns pair-plan trace-trigger
	python3 scripts/check-views.py $(if $(VIEW_SAMPLES),--samples "$(VIEW_SAMPLES)")

.PHONY: test-replies test-windows test-miniwob test-desktop-results
test-windows:
	./scripts/check-windows.sh

test-replies:
	swift build --target VoiceCore -c release
	swiftc $(BENCH_FLAGS) $(filter-out Sources/EMV/Application.swift,$(wildcard Sources/EMV/*.swift)) Tests/ReplyPanel/ReplyPanelTests.swift -o .build/check-replies
	.build/check-replies

test-miniwob:
	python3 scripts/miniwob_report.py docs/data/miniwob/results.csv docs/data/miniwob/validation.csv
	python3 Tests/MiniWoB/Robustness/report.py docs/data/miniwob/chinese.csv --before docs/data/miniwob/chinese-before.csv

test-desktop-results:
	python3 -B scripts/check-desktop-report.py
	python3 -B scripts/desktop_report.py

.PHONY: test-window-text
test-window-text:
	./scripts/check-window-text.sh

.PHONY: desktop-guard-test
desktop-guard-test:
	./scripts/check-desktop-guard.sh
