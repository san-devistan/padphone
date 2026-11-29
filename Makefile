PROJECT := Padphone.xcodeproj
SCHEME := Padphone
DERIVED_DATA := build/DerivedData
CORE := Packages/PadphoneCore
XCODEBUILD := xcodebuild -project $(PROJECT) -scheme $(SCHEME) -derivedDataPath $(DERIVED_DATA)

.PHONY: generate build-mac build-ios-sim test check-core clean

generate:
	xcodegen generate

build-mac: generate
	$(XCODEBUILD) -destination 'generic/platform=macOS' -allowProvisioningUpdates build

build-ios-sim: generate
	$(XCODEBUILD) -destination 'generic/platform=iOS Simulator' build

test: check-core
	cd $(CORE) && swift test

# Hexagonal rule: the core stays free of UI, HID and networking frameworks.
check-core:
	@! grep -rnE '^\s*(@testable\s+)?import\s+(UIKit|AppKit|SwiftUI|CoreHID|IOKit|Network)\b' $(CORE)/Sources \
		|| (echo "PadphoneCore must not import platform frameworks (see AGENTS.md)" && exit 1)

clean:
	rm -rf build $(PROJECT) $(CORE)/.build
