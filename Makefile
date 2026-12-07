# Stom-Pi HMI — Flutter companion app for the Stom-Pi pedalboard
#
# Bare `make` (or `make help`) lists the targets. The three workflows:
#
#   desktop dev   make run
#   desktop .deb  make deb          -> ../stom-pi-hmi-desktop_<version>_<arch>.deb
#   Pi            make pi           cross-build the flutter-pi bundle (arm64)
#                 make deb-pi       -> build/stom-pi-hmi_<version>_arm64.deb
#
# Variables (override on the command line, e.g. `make deploy PI_HOST=pi@other`):
#   PI_HOST    ssh target for deploy/restart           (default pi@tatooine)
#   MODE       debug|release for `make linux`          (default release)
#   FLUTTER / DART / FLUTTERPI   tool overrides

PI_HOST   ?= pi@tatooine
MODE      ?= release

FLUTTER   ?= flutter
DART      ?= dart
FLUTTERPI ?= flutterpi_tool

PI_BUNDLE := build/flutter-pi/aarch64-generic

.DEFAULT_GOAL := help
.PHONY: help deps analyze format test run bundle linux linux-debug pi deb deb-pi \
        deploy restart cache version clean distclean

help: ## list the targets
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[1m%-13s\033[0m %s\n", $$1, $$2}'
	@printf '\n  PI_HOST=%s  MODE=%s\n' '$(PI_HOST)' '$(MODE)'

deps: ## fetch the Dart/Flutter dependencies
	$(FLUTTER) pub get

analyze: deps ## static analysis of lib/ (warnings reported, only errors fail)
	$(FLUTTER) analyze --no-fatal-warnings --no-fatal-infos lib

format: ## dart format lib/
	$(DART) format lib

test: deps ## protocol conformance and widget-free unit tests (test/)
	$(FLUTTER) test --no-pub

run: deps ## run the app on this machine (GTK window)
	$(FLUTTER) run -d linux

bundle: deps ## compile the Dart kernel only (what flutter-pi loads; fast check)
	$(FLUTTER) build bundle

linux: deps ## desktop build, build/linux/*/$(MODE)/bundle
	$(FLUTTER) build linux --$(MODE)

linux-debug: ## desktop debug build (same as `make linux MODE=debug`)
	$(MAKE) linux MODE=debug

pi: deps ## cross-build the arm64 flutter-pi bundle for the Pi
	@command -v $(FLUTTERPI) >/dev/null 2>&1 || { \
		echo "error: $(FLUTTERPI) not found; install with:"; \
		echo "  dart pub global activate flutterpi_tool"; exit 1; }
	$(FLUTTERPI) build --release --arch=arm64

deb: ## build the desktop package (stom-pi-hmi-desktop) into ..
	DEB_BUILD_PROFILES=desktop dpkg-buildpackage -us -uc -b
	@printf 'built: %s\n' "$$(ls -1t ../stom-pi-hmi-desktop_*.deb | head -1)"

deb-pi: ## build the Pi package (arm64) from the flutter-pi bundle
	@test -d $(PI_BUNDLE) || { \
		echo "error: $(PI_BUNDLE) is missing; run 'make pi' first"; exit 1; }
	./debian/build-deb.sh

deploy: ## push the release build to the Pi and start it
	-ssh $(PI_HOST) 'killall flutter-pi' 2>/dev/null || true
	$(FLUTTERPI) run --release

restart: ## restart the agent service on the Pi
	ssh $(PI_HOST) 'sudo systemctl restart stom-pi-hmi'

cache: ## drop the local LV2 plugin cache (rebuilt on next start)
	rm -f "$$HOME/.cache/stom-pi-hmi/lv2_cache.json"

version: ## stamp lib/version.dart with the current commit SHA
	./tool/update_version.sh

clean: ## flutter clean (build/, .dart_tool/, generated plugin manifests)
	$(FLUTTER) clean

distclean: clean ## clean + drop the debian staging trees and dpkg scratch
	rm -rf debian/stom-pi-hmi debian/stom-pi-hmi-desktop debian/.debhelper
	rm -f debian/files debian/*.substvars debian/*.debhelper.log debian/*.postrm.debhelper
