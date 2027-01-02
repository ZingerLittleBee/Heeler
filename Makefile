# Task runner for Heeler. Typical flows:
#   make install                 # build Debug and run it on the connected iPhone
#   make install-ipad            # same, on the connected iPad
#   make testflight VERSION=0.2.0 # first candidate of the intended version
#   make testflight               # another build, same marketing version
#   make plugin                  # publish plugin/ to the plugin branch

PROJECT := Heeler.xcodeproj
SCHEME  := Heeler
ARCHIVE := build/Heeler.xcarchive
DERIVED_DEVICE ?= build/DerivedData-device
DERIVED_SIMULATOR ?= build/DerivedData-simulator
DERIVED ?= $(DERIVED_DEVICE)
APP_ID  ?= $(strip $(shell awk -F= '/^[[:space:]]*HEELER_BUNDLE_ID[[:space:]]*=/{v=$$2; sub(/\/\/.*/,"",v); gsub(/^[[:space:]]+|[[:space:]]+$$/,"",v); if (v!="") id=v} END{print (id!=""?id:"dev.bybee.heeler")}' /dev/null $(wildcard Configs/Signing.xcconfig) $(wildcard Configs/Local.xcconfig)))
SIM     ?= iPhone 17
SIM_IPAD ?= iPad Pro 13-inch (M5)
SIM_DESTINATION ?= platform=iOS Simulator,name=$(SIM)
SIMULATOR_UDID ?=
CI_APP_SHARD ?= all
TEST_FLAGS ?=
TEST_SELECTOR ?=
TEST_XCTESTRUN ?=
export TEST_FLAGS TEST_SELECTOR TEST_XCTESTRUN TOOL_TESTS
export VERSION BUILD TAG DRY_RUN YES SKIP_CI_CHECK BUILDER
export ADHOC_DIR ADHOC_URL ADHOC_UDID ADHOC_IPA ADHOC_PUBLISH_URL
BUILD_FLAGS ?=
JOBS ?= 8
FILTER ?=
IOS_WATCH_DEBOUNCE ?= 1s
LOCAL_CACHE ?= $(HOME)/Library/Caches/HeelerBuild
LOCAL_CACHE_LIMIT ?= 20G
HEELER_BUILD_SLOT_DIR ?= $(LOCAL_CACHE)/build-slots
export HEELER_BUILD_SLOT_DIR
SWIFT_BATCH_COUNT = $(shell expr 2 '*' "$$(sysctl -n hw.ncpu)")
SWIFT_TEST_FLAGS = --disable-index-store -debug-info-format none \
	-Xswiftc -driver-batch-count -Xswiftc $(SWIFT_BATCH_COUNT)
ifndef CI
LOCAL_BUILD_SLOT = python3 scripts/build-slot.py
LOCAL_SWIFT_JOBS = $(JOBS)
LOCAL_SWIFT_JOB_ARGS = --jobs $(JOBS)
LOCAL_XCODEBUILD_JOB_ARGS = -IDEBuildOperationMaxNumberOfConcurrentCompileTasks $(JOBS)
else
LOCAL_BUILD_SLOT =
LOCAL_SWIFT_JOBS =
LOCAL_SWIFT_JOB_ARGS =
LOCAL_XCODEBUILD_JOB_ARGS =
endif
LOCAL_XCODEBUILD = $(strip $(LOCAL_BUILD_SLOT) xcodebuild)
LOCAL_PREFIX_MAPPINGS = $(CURDIR)/$(PROJECT)=/^xcodeproj $(CURDIR)/Packages=/^packages \
	$(CURDIR)/.ci/source-packages=/^source-packages $$(GENERATED_MODULEMAP_DIR)=/^modulemaps
LOCAL_BUILD_ARGS = -clonedSourcePackagesDirPath .ci/source-packages \
	COMPILATION_CACHE_ENABLE_CACHING=YES \
	'COMPILATION_CACHE_CAS_PATH=$(LOCAL_CACHE)/CompilationCache' \
	COMPILATION_CACHE_LIMIT_SIZE=$(LOCAL_CACHE_LIMIT) \
	SWIFT_ENABLE_PREFIX_MAPPING=YES SWIFT_ENABLE_PROJECT_PREFIX_MAPPING=YES \
	CLANG_ENABLE_PREFIX_MAPPING=YES CLANG_ENABLE_PROJECT_PREFIX_MAPPING=YES \
	'SWIFT_OTHER_PREFIX_MAPPINGS=$(LOCAL_PREFIX_MAPPINGS)' \
	'CLANG_OTHER_PREFIX_MAPPINGS=$(LOCAL_PREFIX_MAPPINGS)' \
	COMPILER_INDEX_STORE_ENABLE=NO

# First physical iPhone / iPad paired with devicectl; override with
# `make install DEVICE=<udid>` or `make install-ipad DEVICE_IPAD=<udid>`.
DEVICE ?= $(eval DEVICE := $(shell python3 scripts/find-ios-device.py iPhone))$(DEVICE)
DEVICE_IPAD ?= $(eval DEVICE_IPAD := $(shell python3 scripts/find-ios-device.py iPad))$(DEVICE_IPAD)
RUFF ?= $(if $(shell command -v ruff 2>/dev/null),ruff,$(if $(shell command -v uvx 2>/dev/null),uvx ruff,ruff))

.PHONY: help generate source-packages resolve build test test-app test-kit test-overlay-unit test-ipad test-ci-app test-ci-package test-ci-macos-unit test-ci-macos-session-weak test-ci-macos-transport test-ci-ios-simulator test-ci-overlay-unit test-tools test-weak-network-proxy verify-core-linux-host check-agent-docs check-test-membership check-invariants check-pr-diff check-lint simulator-ui build-device install install-ipad watch-ios-device sim sim-ipad build-sim sim-id archive upload testflight testflight-retry release-status release-check bump publish plugin pair-cli clean check-device check-device-ipad ssh-artifacts verify-ssh-artifacts testflight-changelog testflight-notes testflight-beta

# Command-line DERIVED overrides remain supported for either platform.
test-app test-directory-browser-ui sim build-sim sim-id: DERIVED = $(DERIVED_SIMULATOR)

help: ## Show available targets
	@awk -F':.*## ' '/^[a-z-]+:.*## / { printf "  make %-20s %s\n", $$1, $$2 }' $(MAKEFILE_LIST)

ssh-artifacts: ## Rebuild the pinned HeelerSSH XCFrameworks
	Packages/HeelerSSH/Scripts/build-native.sh

verify-ssh-artifacts: ## Verify HeelerSSH artifact hashes, slices, and policy
	Packages/HeelerSSH/Scripts/verify-native.sh

generate: ## Regenerate the Xcode project from project.yml (XcodeGen)
	xcodegen generate

source-packages: ## Give this checkout its own .ci/source-packages, cloned from the main checkout
	python3 scripts/prepare-source-packages.py

resolve: generate source-packages ## Resolve pinned Swift packages into .ci/source-packages
	xcodebuild -resolvePackageDependencies -project $(PROJECT) -scheme $(SCHEME) \
		-clonedSourcePackagesDirPath .ci/source-packages

build: generate source-packages ## Build Debug for a physical device without installing
	$(LOCAL_XCODEBUILD) -project $(PROJECT) -scheme $(SCHEME) -configuration Debug \
		-destination 'generic/platform=iOS' -derivedDataPath $(DERIVED) \
		-allowProvisioningUpdates $(LOCAL_BUILD_ARGS) build

# What both CI app builds pass after their xcodebuild action.
CI_APP_BUILD = -project $(PROJECT) -scheme $(SCHEME) -configuration Debug \
	-destination 'generic/platform=iOS Simulator' ARCHS="$$(uname -m)" \
	-derivedDataPath '$(CURDIR)/.ci/app-derived' \
	-clonedSourcePackagesDirPath '$(CURDIR)/.ci/source-packages' \
	-onlyUsePackageVersionsFromResolvedFile \
	COMPILATION_CACHE_ENABLE_CACHING=YES \
	'COMPILATION_CACHE_CAS_PATH=$(CURDIR)/.ci/app-compilation-cache' \
	GCC_GENERATE_DEBUGGING_SYMBOLS=NO COMPILER_INDEX_STORE_ENABLE=NO \
	SWIFT_EMIT_LOC_STRINGS=NO ENABLE_DEBUG_DYLIB=NO ENABLE_PREVIEWS=NO \
	'OTHER_SWIFT_FLAGS=$$(inherited) -driver-batch-count $(shell expr 2 '*' "$$(sysctl -n hw.ncpu)")'

ifndef CI
build-ci-app-only: source-packages
endif
.PHONY: build-ci-app-only
build-ci-app-only: ## Compile the committed app and extensions, without the test bundle or a Simulator
ifndef CI
	$(LOCAL_XCODEBUILD) build -project $(PROJECT) -scheme $(SCHEME) -configuration Debug \
		-destination 'generic/platform=iOS Simulator' ARCHS="$$(uname -m)" \
		-derivedDataPath '$(CURDIR)/.ci/app-derived' \
		-onlyUsePackageVersionsFromResolvedFile \
		$(LOCAL_BUILD_ARGS) \
		GCC_GENERATE_DEBUGGING_SYMBOLS=NO \
		SWIFT_EMIT_LOC_STRINGS=NO ENABLE_DEBUG_DYLIB=NO ENABLE_PREVIEWS=NO \
		'OTHER_SWIFT_FLAGS=$$(inherited) -driver-batch-count $(SWIFT_BATCH_COUNT)' \
		$(LOCAL_XCODEBUILD_JOB_ARGS) $(BUILD_FLAGS)
else
	xcodebuild build $(CI_APP_BUILD)
endif

.PHONY: build-ci-app
build-ci-app: ## Compile the committed app, extensions and test bundle without running tests or booting a Simulator
	xcodebuild build-for-testing -enableCodeCoverage NO $(CI_APP_BUILD)

ifeq ($(strip $(TEST_XCTESTRUN)),)
test-app: generate source-packages
endif
test-app: ## Run and count selected app tests on a Simulator, optionally from TEST_XCTESTRUN
ifneq ($(strip $(TEST_XCTESTRUN)),)
	python3 scripts/run-app-simulator-tests.py -xctestrun "$$TEST_XCTESTRUN" \
		-destination '$(SIM_DESTINATION)' test-without-building
else
	$(LOCAL_BUILD_SLOT) python3 scripts/run-app-simulator-tests.py -project $(PROJECT) -scheme $(SCHEME) \
		-destination '$(SIM_DESTINATION)' -derivedDataPath $(DERIVED) \
		-clonedSourcePackagesDirPath .ci/source-packages COMPILER_INDEX_STORE_ENABLE=NO \
		$(LOCAL_XCODEBUILD_JOB_ARGS) $(BUILD_FLAGS) \
		test
endif

test: test-app ## Run the app and HeelerSSH unit test suites on a simulator
	scripts/run-heelerssh-package-tests.sh '$(SIM_DESTINATION)'

# Requires a fresh New Agent form on the installed candidate.
.PHONY: test-directory-browser-ui
test-directory-browser-ui: ## Check first Browse presentation (SIMULATOR_UDID, requires idb)
	@test -n "$(SIMULATOR_UDID)" || { echo "SIMULATOR_UDID is required"; exit 1; }
	python3 scripts/test-remote-directory-browser.py --udid '$(SIMULATOR_UDID)' \
		--output-dir '$(DERIVED)/DirectoryBrowserUI'

test-ipad: ## Run the app and HeelerSSH unit test suites on the iPad simulator
	$(MAKE) test SIM='$(SIM_IPAD)'

test-ci-app: ## Run the committed-project CI app lane (CI_APP_SHARD, no generate)
	HEELER_CI_LANE=app HEELER_CI_APP_SHARD='$(CI_APP_SHARD)' \
		HEELER_CI_SIMULATOR_UDID='$(or $(SIMULATOR_UDID),$(HEELER_CI_SIMULATOR_UDID))' \
		scripts/run-ci-ios-tests.sh

test-ci-package:
	HEELER_CI_LANE=package scripts/run-ci-ios-tests.sh

test-kit: ## Run HeelerKit macOS unit tests (optional FILTER=<regex>, JOBS=8)
	SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=$${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH:-16} \
		$(LOCAL_BUILD_SLOT) swift test --package-path Packages/HeelerKit \
		$(SWIFT_TEST_FLAGS) $(LOCAL_SWIFT_JOB_ARGS) \
		--skip '^Heeler(Transport|Domain)E2ETests(/|\.|$$)' $(if $(strip $(FILTER)),--filter '$(FILTER)')

test-ci-macos-unit:
	HEELER_CI_LANE=macos-unit $(if $(LOCAL_SWIFT_JOBS),HEELER_CI_SWIFT_JOBS='$(LOCAL_SWIFT_JOBS)') $(if $(strip $(FILTER)),HEELER_CI_TEST_FILTER='$(FILTER)') $(LOCAL_BUILD_SLOT) scripts/run-ci-ios-tests.sh

test-ci-macos-session-weak:
	HEELER_CI_LANE=macos-session-weak scripts/run-ci-ios-tests.sh

test-ci-macos-transport:
	HEELER_CI_LANE=macos-transport scripts/run-ci-ios-tests.sh

COMMA := ,
OVERLAY_DERIVED ?= $(DERIVED_SIMULATOR)-overlay
OVERLAY_SKIP_LIVE_TESTS := \
	-skip-testing:HeelerOverlayTests/EasyTierMultiLiveTests \
	-skip-testing:HeelerOverlayTests/TailscaleLiveTests \
	-skip-testing:HeelerOverlayTests/TailscaleTwoTailnetLiveTests \
	-skip-testing:HeelerOverlayTests/ZeroTierLiveTests \
	-skip-testing:HeelerOverlayTests/ZeroTierDupIPTests

test-overlay-unit: ## Run non-live HeelerOverlay unit tests on an iOS Simulator
	cd Packages/HeelerOverlay && xcodebuild test -scheme HeelerOverlay \
		-destination '$(if $(SIMULATOR_UDID),platform=iOS Simulator$(COMMA)id=$(SIMULATOR_UDID),$(SIM_DESTINATION))' \
		-derivedDataPath '$(CURDIR)/$(OVERLAY_DERIVED)' \
		-clonedSourcePackagesDirPath '$(CURDIR)/.ci/overlay-source-packages' \
		-collect-test-diagnostics never COMPILER_INDEX_STORE_ENABLE=NO \
		$(OVERLAY_SKIP_LIVE_TESTS)

test-ci-overlay-unit:
	$(MAKE) test-overlay-unit \
		OVERLAY_DERIVED='.ci/overlay-derived' \
		SIM_DESTINATION='$(if $(HEELER_CI_SIMULATOR_OS),platform=iOS Simulator$(COMMA)name=$(SIM)$(COMMA)OS=$(HEELER_CI_SIMULATOR_OS),$(SIM_DESTINATION))'

test-ci-ios-simulator:
	HEELER_CI_LANE=ios-simulator \
		HEELER_CI_SIMULATOR_UDID='$(or $(SIMULATOR_UDID),$(HEELER_CI_SIMULATOR_UDID))' \
		scripts/run-ci-ios-tests.sh

test-weak-network-proxy: ## Test real TCP impairment, buffering, and proxy cleanup
	python3 scripts/test-weak-network-proxy.py

check-agent-docs: ## Check navigation links and unique ADR numbers
	python3 scripts/check-agent-docs.py

check-test-membership: ## Check that the committed project compiles every app test source
	python3 scripts/check-test-target-membership.py

check-invariants: ## Check Swift safety, layer boundaries, exact pins, and target membership
	python3 scripts/check-swift-invariants.py

check-pr-diff: ## Check the branch adds no comments and leaves CHANGELOG.md alone (BASE=origin/main)
	python3 scripts/check-pr-diff.py --base '$(or $(BASE),origin/main)'

check-lint: ## Check Python scripts with ruff and JS/TS packages with oxlint and tsc
	$(RUFF) check scripts/
	npm --prefix plugin run check
	npm --prefix relay run check
	pnpm --dir adhoc-host run check

test-tools: check-agent-docs check-test-membership check-invariants ## Test agent tooling, or run the named TOOL_TESTS sequentially
	python3 scripts/run-tool-tests.py

# An owner's check on a real box: see docs/guides/herdr-core-testing.md.
verify-core-linux-host: ## Run the herdr-core end-to-end methods on hc-lab (SIMULATOR_UDID=<udid> [LAB=hc-lab] [LAB_PORT=47430])
	@test -n "$(SIMULATOR_UDID)" || { echo "SIMULATOR_UDID is required"; exit 1; }
	python3 scripts/lab/herdr-core-lab-check.py --box '$(or $(LAB),hc-lab)' --port '$(or $(LAB_PORT),47430)' --udid '$(SIMULATOR_UDID)'

simulator-ui: ## Inspect simulator GUI capabilities (optional SIMULATOR_UDID)
	python3 scripts/simulator-ui.py $(if $(SIMULATOR_UDID),--udid '$(SIMULATOR_UDID)')

.PHONY: test-device-discovery
test-device-discovery: ## Test physical-device selection and explicit overrides
	python3 scripts/test-find-ios-device.py

check-device:
	@test -n "$(DEVICE)" || { echo "No physical iPhone found; pass DEVICE=<device identifier>"; exit 1; }

# Builds against the concrete device so automatic signing can register it
# in the development profile; the generic `build` target cannot.
build-device: check-device generate source-packages
	$(LOCAL_XCODEBUILD) -project $(PROJECT) -scheme $(SCHEME) -configuration Debug \
		-destination 'platform=iOS,id=$(DEVICE)' -derivedDataPath $(DERIVED) \
		-allowProvisioningUpdates -allowProvisioningDeviceRegistration $(LOCAL_BUILD_ARGS) build

install: build-device ## Build Debug, install on the iPhone, and relaunch it
	xcrun devicectl device install app --device $(DEVICE) \
		$(DERIVED)/Build/Products/Debug-iphoneos/Heeler.app
	xcrun devicectl device process launch --terminate-existing --device $(DEVICE) $(APP_ID) \
		|| echo "Installed, but the launch was refused (device locked?). Unlock it and open Heeler."

check-device-ipad:
	@test -n "$(DEVICE_IPAD)" || { echo "No physical iPad found; pass DEVICE_IPAD=<device identifier>"; exit 1; }

install-ipad: check-device-ipad ## Build Debug, install on the iPad, and relaunch it
	$(MAKE) install DEVICE="$(DEVICE_IPAD)"

watch-ios-device: ## Watch iOS code and install to a connected iPhone/iPad
	@command -v watchexec >/dev/null || { echo "watchexec not found. Install with: brew install watchexec"; exit 1; }
	watchexec \
		--watch Sources \
		--watch Packages/HeelerSSH/Sources \
		--watch Packages/HeelerSSH/NativeSupport \
		--watch Packages/HeelerSSH/Package.swift \
		--watch project.yml \
		--exts swift,h,modulemap,yml,plist,xcprivacy,entitlements,resolved,json,png,webp,ttf \
		--debounce "$(IOS_WATCH_DEBOUNCE)" \
		--on-busy-update queue \
		-- make install DEVICE="$(DEVICE)"

sim: generate source-packages ## Build Debug and run it on the simulator (override with SIM=<name>)
	$(LOCAL_XCODEBUILD) -project $(PROJECT) -scheme $(SCHEME) -configuration Debug \
		-destination 'platform=iOS Simulator,name=$(SIM)' -derivedDataPath $(DERIVED) \
		$(LOCAL_BUILD_ARGS) build
	xcrun simctl boot '$(SIM)' 2>/dev/null || true
	open -a Simulator
	xcrun simctl install booted $(DERIVED)/Build/Products/Debug-iphonesimulator/Heeler.app
	xcrun simctl launch --terminate-running-process booted $(APP_ID)

sim-ipad: ## Build Debug and run it on the iPad simulator (override with SIM_IPAD=<name>)
	$(MAKE) sim SIM='$(SIM_IPAD)'

build-sim: generate source-packages ## Build Debug for SIM_DESTINATION using .ci/source-packages
	$(LOCAL_XCODEBUILD) -project $(PROJECT) -scheme $(SCHEME) -configuration Debug \
		-destination '$(SIM_DESTINATION)' -derivedDataPath $(DERIVED) \
		$(LOCAL_BUILD_ARGS) $(LOCAL_XCODEBUILD_JOB_ARGS) $(BUILD_FLAGS) build

sim-id: build-sim ## Install and launch the app on SIMULATOR_UDID only
	@test -n "$(SIMULATOR_UDID)" || { echo "SIMULATOR_UDID is required; pass SIMULATOR_UDID=<uuid>"; exit 1; }
	@case '$(SIM_DESTINATION)' in \
	  *booted*) echo "sim-id refuses a generic booted destination"; exit 1 ;; \
	  *id=$(SIMULATOR_UDID)*) ;; \
	  *) echo "SIM_DESTINATION must include id=$(SIMULATOR_UDID) (got '$(SIM_DESTINATION)')"; exit 1 ;; \
	esac
	xcrun simctl boot '$(SIMULATOR_UDID)' 2>/dev/null || true
	xcrun simctl bootstatus '$(SIMULATOR_UDID)' -b
	xcrun simctl install '$(SIMULATOR_UDID)' $(DERIVED)/Build/Products/Debug-iphonesimulator/Heeler.app
	xcrun simctl launch --terminate-running-process '$(SIMULATOR_UDID)' $(APP_ID)

archive: generate ## Archive locally for inspection (no distribution upload)
	@# HEELER_SOURCE_REVISION names the commit in About › Acknowledgements;
	@# empty unless HEAD is pushed and only the build number is uncommitted.
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration Release \
		-destination 'generic/platform=iOS' -archivePath $(ARCHIVE) \
		-allowProvisioningUpdates SWIFT_OPTIMIZATION_LEVEL=-Osize \
		SWIFT_COMPILATION_MODE=wholemodule LLVM_LTO=YES_THIN SWIFT_LTO=YES_THIN \
		HEELER_SOURCE_REVISION=$$(scripts/source-revision.sh) archive

# Options are make variables, not flags: make eats `--dry-run` as its own -n and
# rejects unknown long options, so a flag would never reach the recipe.
.PHONY: adhoc adhoc-page adhoc-publish test-adhoc
adhoc: ## Export a local Ad Hoc IPA and page (ADHOC_URL, ADHOC_UDID)
	@python3 scripts/adhoc.py build

adhoc-page: ## Prepare an existing IPA's installation page (ADHOC_DIR, ADHOC_URL)
	@python3 scripts/adhoc.py page

adhoc-publish: ## Verify and publish an IPA to Cloudflare (ADHOC_IPA, ADHOC_PUBLISH_URL)
	@python3 -u scripts/adhoc-publish.py

test-adhoc: ## Verify Ad Hoc packaging, publishing and download service
	python3 scripts/test-adhoc.py
	python3 scripts/test-adhoc-publish.py
	node --test adhoc-host/test/*.test.mjs

testflight: ## Cut and push a build tag; CI uploads (VERSION=X.Y.Z BUILDER=xcode-cloud DRY_RUN=1 YES=1 SKIP_CI_CHECK=1)
	@python3 scripts/testflight.py cut

testflight-retry: ## Resume the original candidate run, or finish an Xcode Cloud build's record (TAG=builds/X.Y.Z/N)
	@python3 scripts/testflight.py retry

release-status: ## Read recorded candidate state, not live store status (TAG=builds/X.Y.Z/N)
	@python3 scripts/testflight.py status

release-check: ## Start a signing/validation rehearsal, no upload (VERSION=X.Y.Z, or BUILDER=xcode-cloud on a pushed branch)
	@python3 scripts/testflight.py check

testflight-changelog: ## List merged changes without a changelog entry and check the notes (VERSION=X.Y.Z)
	@python3 scripts/testflight.py changelog

testflight-notes: ## List changelog entries external testers have not had (TAG=builds/X.Y.Z/N [SINCE=commit])
	@python3 scripts/testflight.py notes

testflight-beta: ## Set What to Test, add to external testing, submit for review (TAG=... NOTES=notes.txt)
	@python3 scripts/testflight.py beta

publish upload bump:
	@echo "$@ is retired. Use make testflight VERSION=X.Y.Z (then make testflight for another build)." >&2
	@echo "App Store publication selects an existing TestFlight build in App Store Connect. See docs/guides/releasing.md." >&2
	@exit 1

# Phony as well: plugin/ is a directory, so make would call the target up to date.
plugin: ## Publish plugin/ from origin/main to the plugin branch (SOURCE=<rev> DRY_RUN=1 YES=1)
	@SOURCE='$(SOURCE)' DRY_RUN='$(DRY_RUN)' YES='$(YES)' scripts/publish-plugin.sh

pair-cli: ## Publish heeler-pair from origin/main to npm (SOURCE=<rev> DRY_RUN=1 YES=1)
	@SOURCE='$(SOURCE)' DRY_RUN='$(DRY_RUN)' YES='$(YES)' scripts/publish-pair-cli.sh

clean: ## Remove local build products
	rm -rf build
