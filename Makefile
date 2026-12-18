APP := build/Build/Products/Debug/Scheduler.app
RELEASE_APP := build/Build/Products/Release/Scheduler.app
VERSION := $(shell sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p' project.yml)
DIST := build/dist

.PHONY: test project app release dist run tui tui-check tui-gallery walkthrough walkthrough-quick gallery clean

# Core logic tests (no Xcode project needed).
test:
	swift test

# Regenerate Scheduler.xcodeproj from project.yml.
project:
	xcodegen generate

# Build the app into ./build.
app: project
	xcodebuild -project Scheduler.xcodeproj -scheme Scheduler -configuration Debug -derivedDataPath build build

# Optimised build, for everyday use: build/Build/Products/Release/Scheduler.app
release: project
	xcodebuild -project Scheduler.xcodeproj -scheme Scheduler -configuration Release -derivedDataPath build build

# What a release ships: the optimised app, built for Apple silicon, zipped, with the zip's SHA-256.
dist: project
	xcodebuild -project Scheduler.xcodeproj -scheme Scheduler -configuration Release -derivedDataPath build ONLY_ACTIVE_ARCH=NO ARCHS=arm64 build
	codesign --verify --deep --strict $(RELEASE_APP)
	rm -rf $(DIST)
	mkdir -p $(DIST)
	ditto -c -k --sequesterRsrc --keepParent $(RELEASE_APP) $(DIST)/Scheduler-$(VERSION).zip
	shasum -a 256 $(DIST)/Scheduler-$(VERSION).zip

run: app
	open $(APP)

# The terminal version, built from this folder: the same jobs as the app.
tui:
	swift build --product scheduler-tui
	.build/debug/scheduler-tui

# Development check for the terminal version: the built command driven in real pseudo-terminals, in
# throwaway folders under build/tui-check. One copy alone, two together, a terminal that stops
# reading, and the app (started hidden) taking the jobs over and giving them back.
tui-check: app
	swift build
	python3 -I Scripts/tui-check.py

# The terminal version's screens as text, one file each in build/tui-gallery, to read beside the
# app's pictures in build/gallery.
tui-gallery:
	rm -rf build/tui-gallery
	SCHEDULER_TUI_FRAMES=$(CURDIR)/build/tui-gallery swift test --filter SchedulerTUITests
	ls build/tui-gallery | wc -l

# Development check: the built app drives itself through its main actions in a throwaway folder,
# saving pictures of the window and a pass/fail log to build/walkthrough.
# Started with "open" so it launches like a normal app; -W waits for it to quit.
WALK := --env "SCHEDULER_HOME=$(CURDIR)/build/walkthrough-home" --env "SCHEDULER_WALKTHROUGH=$(CURDIR)/build/walkthrough"

walkthrough: app
	rm -rf build/walkthrough build/walkthrough-home
	open -W -n $(WALK) $(APP)
	cat build/walkthrough/walkthrough.log

# The same, without the wait of up to a minute for a scheduled run at the end.
walkthrough-quick: app
	rm -rf build/walkthrough build/walkthrough-home
	open -W -n $(WALK) --env SCHEDULER_WALKTHROUGH_QUICK=1 $(APP)
	cat build/walkthrough/walkthrough.log

# Development check for the look: the built app fills itself with the design's sample jobs and saves a
# picture of each screen to build/gallery, in the light and the dark appearance, to hold beside the design.
# -g keeps it from coming to the front while it works.
gallery: app
	rm -rf build/gallery build/gallery-home
	open -g -W -n --env "SCHEDULER_HOME=$(CURDIR)/build/gallery-home" --env "SCHEDULER_GALLERY=$(CURDIR)/build/gallery" $(APP)
	cat build/gallery/walkthrough.log

clean:
	rm -rf build .build Scheduler.xcodeproj
