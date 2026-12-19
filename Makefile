APP_NAME = MP3 Cutter
BUNDLE_ID = com.vitaly.mp3cutter
VERSION = 1.0
BUILD_DIR = build
APP = $(BUILD_DIR)/$(APP_NAME).app
ICON = Resources/AppIcon.icns

.PHONY: all build test icon app dmg run clean

all: test app

build:
	swift build -c release

test:
	swift test

icon: $(ICON)

$(ICON): Scripts/make-icon.swift
	swift Scripts/make-icon.swift "$@"

# build-app.sh compiles (release by default) and signs the bundle.
app: $(ICON)
	APP_NAME="$(APP_NAME)" BUNDLE_ID="$(BUNDLE_ID)" BUILD_DIR="$(BUILD_DIR)" VERSION="$(VERSION)" Scripts/build-app.sh

dmg: app
	APP_NAME="$(APP_NAME)" BUILD_DIR="$(BUILD_DIR)" VERSION="$(VERSION)" Scripts/make-dmg.sh

run: app
	open "$(APP)"

clean:
	rm -rf $(BUILD_DIR) dist
