SHELL := /bin/bash
PKG := Packages/SignerKit

.PHONY: gen test try-tweaks ipa phone-test ipas lint format open clean

gen:
	xcodegen generate --spec project.yml

# As a release build too, which is what people get. A dangling pointer once passed every test in the debug build and
# broke every signature in the other one.
test:
	@source scripts/lib.sh; \
	swift test --package-path $(PKG) $(SWIFTPM_FLAGS) & debug=$$!; \
	swift test --package-path $(PKG) $(SWIFTPM_FLAGS) -c release -Xswiftc -enable-testing --scratch-path build/release-tests; \
	release=$$?; wait $$debug && exit $$release

# Starts an app with a tweak in the simulator that is running. See what it says.
try-tweaks:
	scripts/try-tweaks.sh

ipa:
	scripts/build-ipa.sh Signer

# An app and a tweak for trying everything on a phone.
phone-test:
	scripts/build-phone-test.sh

# Both at once, each with its own derived data so that they do not lock each other out.
ipas: gen
	@SIGNER_GENERATED=1 SIGNER_DD=build/dd-probe scripts/build-ipa.sh Probe & probe=$$!; \
	SIGNER_GENERATED=1 scripts/build-ipa.sh Signer; signer=$$?; \
	wait $$probe && exit $$signer

lint:
	shellcheck -x scripts/*.sh
	swiftformat --lint .

format:
	swiftformat .

open: gen
	open Signer.xcodeproj

clean:
	rm -rf build Signer.xcodeproj $(PKG)/.build
