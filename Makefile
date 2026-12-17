APP := build/Build/Products/Debug/Scheduler.app

.PHONY: test project app release run walkthrough walkthrough-quick gallery clean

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

run: app
	open $(APP)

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
