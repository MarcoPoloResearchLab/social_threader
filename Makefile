MOBILE_DIR ?= mobile
MOBILE_NPM ?= npm
MOBILE_APPLE_BUILD_ARGS ?=
MOBILE_ANDROID_BUILD_DIR ?= /tmp/social-threader-mobile-android-aab
MOBILE_ANDROID_VERSION_CODE ?= local
MOBILE_ANDROID_BUNDLE_ARGS ?=
MOBILE_ANDROID_PUBLISH_ARGS ?=
MOBILE_ANDROID_BUNDLE_SCRIPT := $(MOBILE_DIR)/scripts/build-android-bundle.mjs
MOBILE_ANDROID_PUBLISH_SCRIPT := $(MOBILE_DIR)/scripts/publish-android-play.mjs
LOCAL_ENV_FILE ?= .env
LOCAL_TAUTH_ROOT ?= .cache/local-tauth
TAUTH_TEST_FIXTURE_BIN ?=
export SOCIAL_THREADER_TAUTH_FIXTURE_DIR := $(abspath $(LOCAL_TAUTH_ROOT))/prepared
MOBILE_PORT ?= 8081
MOBILE_EXPECT ?= /usr/bin/expect
ANDROID_SDK_ROOT ?= $(HOME)/Library/Android/sdk
ANDROID_HOME ?= $(ANDROID_SDK_ROOT)
ANDROID_STUDIO_JAVA_HOME ?= /Applications/Android Studio.app/Contents/jbr/Contents/Home
ANDROID_TOOL_PATH := $(ANDROID_SDK_ROOT)/emulator:$(ANDROID_SDK_ROOT)/platform-tools:$(ANDROID_SDK_ROOT)/cmdline-tools/latest/bin:$(ANDROID_SDK_ROOT)/tools/bin

.PHONY: test browser-test go-test go-vet go-format-check shell-check lint go-mod-verify ci release publish deploy local-config local-up local-down local-logs local-smoke container-check mobile-install mobile-check run-ios run-android build-ios build-android mobile-android-bundle submit-android

browser-test:
	npm test

.PHONY: sync-product-catalog test-product-catalog
sync-product-catalog:
	python3 scripts/sync-product-catalog.py --source "$(MPR_UI_SOURCE)"
	@cd "$(MOBILE_DIR)" && $(MOBILE_NPM) run sync-shared

test-product-catalog:
	node --test tests/productCatalogSnapshot.test.js

go-test:
	go test ./... -count=1 -timeout=45s

go-vet:
	go vet ./...

go-format-check:
	@unformatted_files="$$(gofmt -l cmd internal)"; \
	test -z "$$unformatted_files" || { printf 'Go files require gofmt:\n%s\n' "$$unformatted_files" >&2; exit 1; }

shell-check:
	bash -n scripts/local-smoke.sh
	node --check scripts/local-tauth-fixture.mjs
	node --check scripts/local-tauth-session.mjs

lint: go-vet go-format-check shell-check

go-mod-verify:
	go mod verify

.PHONY: test-installed-gateway
test-installed-gateway:
	bash tests/installed-gateway.sh

test: test-installed-gateway test-product-catalog test-local-tauth-fixture browser-test go-test

ci: verify-mobile-source
	@$(MAKE) ci-verified

.PHONY: ci-verified
ci-verified: test lint go-mod-verify mobile-check test-ios-build test-android-build

FWD_EXECUTABLE ?= fwd

.PHONY: release publish deploy

.PHONY: validate
validate:
	@"$(FWD_EXECUTABLE)" app-validate --app-root "$(CURDIR)" </dev/null

release publish deploy:
	@application_root="$$(git rev-parse --show-toplevel)"; \
	if ! command -v "$(FWD_EXECUTABLE)" >/dev/null 2>&1; then \
		printf 'Gateway runtime is unavailable: %s. Install a released runtime and add its command directory to PATH.\n' \
			"$(FWD_EXECUTABLE)" >&2; \
		exit 2; \
	fi; \
	exec "$(FWD_EXECUTABLE)" "$@" --app-root "$${application_root}"

.PHONY: local-tauth-prepare test-local-tauth-fixture
local-tauth-prepare:
	@env -u GOOGLE_CLIENT_ID -u TAUTH_JWT_SIGNING_KEY TAUTH_TEST_FIXTURE_BIN="$(TAUTH_TEST_FIXTURE_BIN)" bash -ceu 'set -a; source "$$1"; set +a; exec node scripts/local-tauth-fixture.mjs prepare "$$2"' -- "$(abspath $(LOCAL_ENV_FILE))" "$(abspath $(LOCAL_TAUTH_ROOT))"

test-local-tauth-fixture:
	node --test tests/localTauthFixture.integration.mjs

local-config: local-tauth-prepare
	@SOCIAL_THREADER_ENV_FILE="$(LOCAL_ENV_FILE)" docker compose --env-file "$(LOCAL_ENV_FILE)" config --quiet

.PHONY: up down
up: local-up

down: local-down

local-up: local-tauth-prepare
	@test -f "$(LOCAL_ENV_FILE)" || { printf 'missing local environment file: %s\n' "$(LOCAL_ENV_FILE)" >&2; exit 2; }
	@SOCIAL_THREADER_ENV_FILE="$(LOCAL_ENV_FILE)" docker compose --env-file "$(LOCAL_ENV_FILE)" up --build --detach --wait --wait-timeout 120

local-down:
	@SOCIAL_THREADER_ENV_FILE="$(LOCAL_ENV_FILE)" docker compose --env-file "$(LOCAL_ENV_FILE)" down

local-logs:
	@SOCIAL_THREADER_ENV_FILE="$(LOCAL_ENV_FILE)" docker compose --env-file "$(LOCAL_ENV_FILE)" logs --follow

local-smoke:
	@LOCAL_TAUTH_ROOT="$(abspath $(LOCAL_TAUTH_ROOT))" bash scripts/local-smoke.sh

container-check:
	docker build --target api .
	docker build --target fake-llm-proxy .
	docker build --target local-web .
	docker build --target pages .

mobile-install:
	@cd "$(MOBILE_DIR)" && $(MOBILE_NPM) ci

.PHONY: mobile-update-dependencies
mobile-update-dependencies: mobile-install
	@cd "$(MOBILE_DIR)" && $(MOBILE_NPM) exec -- expo install --fix

mobile-check: mobile-install
	@cd "$(MOBILE_DIR)" && $(MOBILE_NPM) run check

run-ios: mobile-install
	@cd "$(MOBILE_DIR)" && SOCIAL_THREADER_MOBILE_EXPECT="$(MOBILE_EXPECT)" SOCIAL_THREADER_MOBILE_PORT="$(MOBILE_PORT)" $(MOBILE_NPM) run ios -- --port "$(MOBILE_PORT)" --clear

run-android: mobile-install
	@cd "$(MOBILE_DIR)" && ANDROID_HOME="$(ANDROID_HOME)" ANDROID_SDK_ROOT="$(ANDROID_SDK_ROOT)" SOCIAL_THREADER_MOBILE_PORT="$(MOBILE_PORT)" PATH="$(ANDROID_TOOL_PATH):$$PATH" $(MOBILE_NPM) run android -- --port "$(MOBILE_PORT)" --localhost --clear

build-ios:
	@CI=1 node "$(CURDIR)/$(MOBILE_DIR)/scripts/build-ios.mjs" $(MOBILE_APPLE_BUILD_ARGS) </dev/null

.PHONY: prepare-ios verify-ios
prepare-ios:
	@cd "$(MOBILE_DIR)" && CI=1 npm run prepare:ios </dev/null

verify-ios:
	@CI=1 node "$(MOBILE_DIR)/scripts/verify-ios-preparation.mjs" </dev/null

build-android: mobile-android-bundle

mobile-android-bundle: verify-android
	@$(MAKE) mobile-android-bundle-verified

.PHONY: mobile-android-bundle-verified
mobile-android-bundle-verified: mobile-check
	@echo "==> [mobile-android-bundle] Building signed Social Threader Android App Bundle"
	@ANDROID_HOME="$(ANDROID_HOME)" ANDROID_SDK_ROOT="$(ANDROID_SDK_ROOT)" ANDROID_STUDIO_JAVA_HOME="$(ANDROID_STUDIO_JAVA_HOME)" node "$(MOBILE_ANDROID_BUNDLE_SCRIPT)" --mobile-dir "$(MOBILE_DIR)" --build-dir "$(MOBILE_ANDROID_BUILD_DIR)" --android-sdk-root "$(ANDROID_SDK_ROOT)" --version-code "$(MOBILE_ANDROID_VERSION_CODE)" $(MOBILE_ANDROID_BUNDLE_ARGS)

submit-android:
	@echo "==> [submit-android] Submitting Social Threader Android App Bundle to Google Play"
	@node "$(MOBILE_ANDROID_PUBLISH_SCRIPT)" --mobile-dir "$(MOBILE_DIR)" $(MOBILE_ANDROID_PUBLISH_ARGS)

.PHONY: test-ios-build
test-ios-build:
	FWD_EXECUTABLE="$(FWD_EXECUTABLE)" node --test mobile/scripts/ios-build.integration.mjs

.PHONY: mobile-resolve-dependencies
mobile-resolve-dependencies:
	@cd "$(MOBILE_DIR)" && $(MOBILE_NPM) install --package-lock-only --ignore-scripts

.PHONY: test-android-build
test-android-build:
	node --test mobile/scripts/android-build.integration.mjs

.PHONY: prepare-android verify-android verify-mobile-source
prepare-android:
	@cd "$(MOBILE_DIR)" && CI=1 node scripts/prepare-android.mjs </dev/null

verify-android:
	@CI=1 node "$(MOBILE_DIR)/scripts/verify-android-preparation.mjs" </dev/null

verify-mobile-source:
	@$(MAKE) verify-ios
	@$(MAKE) verify-android

.PHONY: test-android-native-bundle
test-android-native-bundle: verify-android
	@CI=1 node "$(MOBILE_DIR)/scripts/validate-android-bundle.mjs" </dev/null
