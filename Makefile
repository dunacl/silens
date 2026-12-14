# Silens — common tasks. Run `make` (or `make help`) for the list.
#
# Thin wrappers around xcodebuild, swift test and Scripts/: CI calls the scripts directly, so this file adds
# nothing CI depends on.

SHELL        := /bin/zsh
.SHELLFLAGS  := -eu -o pipefail -c
.DEFAULT_GOAL := help

PROJECT      := Silens.xcodeproj
SCHEME       := Silens
PACKAGE      := Packages/SilensCore
DERIVED      := build/debug
APP          := $(DERIVED)/Build/Products/Debug/Silens.app
BUNDLE_ID    := cl.hint.Silens
SNAPSHOTS    := build/snapshots
HOURS        ?= 24
FILTER       ?=

XCODEBUILD   := xcodebuild -project $(PROJECT) -scheme $(SCHEME) -destination 'generic/platform=macOS' \
                -derivedDataPath $(DERIVED) CODE_SIGN_IDENTITY=- -quiet

.PHONY: help build run stop icons release \
        test test-live test-pinned test-hardware test-one check coverage smoke api-smoke snapshots soak \
        log reset-permission reset-settings clean

help: ## Show this list
	@awk 'BEGIN {FS = ":.*## "} /^[a-zA-Z_-]+:.*## / {printf "  \033[1m%-18s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)

# ── Build ──────────────────────────────────────────────────────────────────────────────────────────────────────────

build: ## Build the app (Debug, ad-hoc signed) → build/debug
	$(XCODEBUILD) -configuration Debug build
	@echo "→ $(APP)"

run: build stop ## Build and launch the Debug app (quits a running copy first)
	open "$(APP)"

stop: ## Quit a running Silens (it releases every adjusted app first)
	@osascript -e 'if application id "$(BUNDLE_ID)" is running then tell application id "$(BUNDLE_ID)" to quit' >/dev/null

icons: ## Regenerate the app icon and menu-bar icon in App/Assets.xcassets (Scripts/make-icons.swift)
	swift Scripts/make-icons.swift

release: ## Release DMG → build/release (ad-hoc unless SIGN_IDENTITY / TEAM_ID / NOTARY_PROFILE are set)
	Scripts/build-release.sh

# ── Tests ──────────────────────────────────────────────────────────────────────────────────────────────────────────

test: ## Unit tests + coverage, as in CI → build/test-results
	Scripts/test-core.sh

test-live: ## All tests incl. live taps (needs audio output + "System Audio Recording" for the terminal)
	cd $(PACKAGE) && SILENS_LIVE_TAP_TESTS=1 swift test

test-pinned: ## Live test: app pinned to a non-default device (needs 2 output devices)
	cd $(PACKAGE) && SILENS_LIVE_TAP_TESTS=1 swift test --filter PinnedDevice

test-hardware: ## Phase 3 hardware checks: tap stream position, sample-rate change, pinned device (docs/hardware-checks.md)
	cd $(PACKAGE) && SILENS_LIVE_TAP_TESTS=1 swift test --filter 'HardwareChecks|PinnedDevice'

test-one: ## Run tests matching FILTER, e.g. make test-one FILTER=GroupingTests
	@[[ -n "$(FILTER)" ]] || { echo "usage: make test-one FILTER=<test, suite or target>"; exit 2; }
	cd $(PACKAGE) && SILENS_LIVE_TAP_TESTS=1 swift test --filter '$(FILTER)'

coverage: test ## Unit tests, then print the coverage summary
	@cat build/test-results/coverage.txt

smoke: build ## Launch check: the app must stay up for 8 s
	Scripts/smoke-launch.sh "$(APP)" 8

api-smoke: ## Core Audio API smoke test (what CI runs on macOS 15)
	Scripts/ci-api-smoke.sh

check: test build smoke ## Everything CI runs locally: unit tests, app build, launch check

snapshots: build ## Render the menu and Settings in every style/theme → build/snapshots
	@mkdir -p "$(SNAPSHOTS)"
	"$(APP)/Contents/MacOS/Silens" --snapshot-dir "$(abspath $(SNAPSHOTS))"
	@echo "→ $(SNAPSHOTS)"

soak: ## Long-run check of the running app (HOURS=24 by default; Ctrl-C to stop early)
	Scripts/soak-app.sh $(HOURS)

# ── Debugging ─────────────────────────────────────────────────────────────────────────────────────────────────────

log: ## Stream the engine log (state changes, rebuilds, failures, IO overloads)
	/usr/bin/log stream --info --predicate 'subsystem == "$(BUNDLE_ID)"'

reset-permission: ## Forget the audio-capture permission (the prompt appears again)
	tccutil reset AudioCapture $(BUNDLE_ID)

reset-settings: stop ## Delete all Silens settings (volumes, history, preferences)
	-defaults delete $(BUNDLE_ID)

clean: ## Delete build output (build/, .build/)
	rm -rf build .build $(PACKAGE)/.build Spikes/.build
