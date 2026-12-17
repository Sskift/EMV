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

.PHONY: test-replies test-windows test-miniwob test-desktop-results test-calculator
test-calculator:
	bash Tests/CalculatorKeys/run.sh

test-windows:
	./scripts/check-windows.sh

test-replies:
	swift build --target VoiceCore -c release
	swiftc $(BENCH_FLAGS) $(filter-out Sources/EMV/Application.swift,$(wildcard Sources/EMV/*.swift)) Tests/ReplyPanel/ReplyPanelTests.swift -o .build/check-replies
	.build/check-replies

test-miniwob:
	python3 -B Tests/MiniWoB/Tabs/test_report.py
	python3 -B Tests/MiniWoB/Tabs/report.py
	python3 scripts/miniwob_report.py docs/data/miniwob/results.csv docs/data/miniwob/validation.csv docs/data/miniwob/third.csv
	python3 Tests/MiniWoB/Robustness/report.py docs/data/miniwob/chinese.csv --before docs/data/miniwob/chinese-before.csv

test-desktop-results:
	python3 -B scripts/check-desktop-report.py
	python3 -B scripts/selection_report.py
	python3 -B scripts/desktop_report.py
	python3 -B scripts/named_editor_report.py --interrupted docs/data/desktop-06/named-063/01.ndjson docs/data/desktop-06/named-063/0[2-6].ndjson
	python3 -B scripts/named_editor_report.py docs/data/desktop-06/named-064.ndjson
	python3 -B scripts/named_editor_report.py --all-attempts docs/data/desktop-06/named-066/*.ndjson
	python3 -B scripts/front_report.py docs/data/desktop-06/front-066 16 17 18
	python3 -B scripts/named_editor_report.py --all-attempts docs/data/desktop-06/named-066*/*.ndjson
	python3 -B scripts/front_report.py docs/data/desktop-06/front-066-followup 19
	python3 -B scripts/front_report.py docs/data/desktop-06/front-066-followup --controller 20 21 22
	python3 -B scripts/named_editor_report.py docs/data/desktop-06/named-067/*.ndjson
	python3 -B scripts/named_editor_report.py --all-attempts docs/data/desktop-06/named-067*/*.ndjson
	python3 -B scripts/prefetch_report.py
	python3 -B scripts/panel_report.py
	python3 -B scripts/window_receipts.py

.PHONY: test-window-text
test-window-text:
	./scripts/check-window-text.sh

.PHONY: desktop-guard-test
desktop-guard-test:
	./scripts/check-desktop-guard.sh

# Audit the stored traces without screen capture, desktop interaction or services.
.PHONY: test-perception replay-perception
test-perception:
	python3 -B Tests/Perception/VisualCheck/report.py
	python3 -B Tests/Perception/Video/report.py Tests/Perception/Video/measurements.csv
	python3 -B Tests/Perception/Video/Stream/review.py Tests/Perception/Video/Stream/measurements.csv
	python3 -B Tests/Perception/Video/Stream/review.py --probe Tests/Perception/Video/Stream/probe.csv
	python3 -B Tests/Perception/Video/Stream/review.py --context Tests/Perception/Video/Stream/context.csv
	python3 -B Tests/Perception/Video/Stream/review.py --probe --context Tests/Perception/Video/Stream/probe-context.csv
	python3 -I Tests/Perception/MCP/transport.py --summary Tests/Perception/MCP/stdio-samples.csv
	python3 -I Tests/Perception/MCP/queue_delay.py --summary Tests/Perception/MCP/queue-samples.csv
	python3 -I Tests/Perception/MCP/queue_delay.py --summary Tests/Perception/MCP/queue-repeat.csv
	python3 -I Tests/Perception/MCP/test_queue.py
	python3 -B Tests/Perception/ScreenSpot/test_score.py
	python3 -B Tests/Perception/ScreenSpot/score.py Tests/Perception/ScreenSpot/measurements.csv
	python3 -B Tests/Perception/Screen2AX/ambiguity.py
	python3 -B Tests/Perception/Screen2AX/preview.py
	python3 -B Tests/Perception/Screen2AX/test_evaluate.py
	python3 -B Tests/Perception/Screen2AX/evaluate.py Tests/Perception/Screen2AX/measurements.csv
	python3 -B Tests/Perception/Screen2AX/test_rank.py
	python3 -B Tests/Perception/Screen2AX/rank_report.py Tests/Perception/Screen2AX/basic.csv Tests/Perception/Screen2AX/linked.csv
	python3 -B Tests/Perception/Screen2AX/test_lead.py
	python3 -B Tests/Perception/Screen2AX/lead.py --arm tree_fast --arm linked_fast
	python3 -B Tests/Perception/Screen2AX/test_retrieve.py
	python3 -B Tests/Perception/Screen2AX/retrieve_report.py
	python3 -B Tests/Perception/Screen2AX/rerank_report.py
	python3 -B Tests/Perception/Hybrid/test_report.py
	python3 -B Tests/Perception/Hybrid/report.py Tests/Perception/Hybrid/measurements.csv

# Only synthetic windows and stubs. Upstream SKFIY-NEXT checkout is optional.
replay-perception: test-perception
	bash Tests/Perception/MCP/check-signal.sh
	bash Tests/Perception/Hybrid/run.sh
	bash Tests/Perception/VisualCheck/run.sh
ifdef SKFIY_NEXT
	bash Tests/Perception/MCP/check-cache.sh "$(SKFIY_NEXT)"
	bash Tests/Perception/MCP/check-transport.sh "$(SKFIY_NEXT)"
	bash Tests/Perception/MCP/check-transport.sh "$(SKFIY_NEXT)" --queue
endif
