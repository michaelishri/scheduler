APP := build/Build/Products/Debug/Scheduler.app

.PHONY: test project app run walkthrough walkthrough-quick clean

# Core logic tests (no Xcode project needed).
test:
	swift test

# Regenerate Scheduler.xcodeproj from project.yml.
project:
	xcodegen generate

# Build the app into ./build.
app: project
	xcodebuild -project Scheduler.xcodeproj -scheme Scheduler -configuration Debug -derivedDataPath build build

run: app
	open $(APP)

# Development check: drives the built app through its main actions in a throwaway folder,
# saving pictures of the window and a pass/fail log to build/walkthrough.
walkthrough: app
	rm -rf build/walkthrough build/walkthrough-home
	SCHEDULER_HOME="$(CURDIR)/build/walkthrough-home" SCHEDULER_WALKTHROUGH="$(CURDIR)/build/walkthrough" $(APP)/Contents/MacOS/Scheduler
	cat build/walkthrough/walkthrough.log

# The same, without the minute-long wait for a scheduled run at the end.
walkthrough-quick: app
	rm -rf build/walkthrough build/walkthrough-home
	SCHEDULER_WALKTHROUGH_QUICK=1 SCHEDULER_HOME="$(CURDIR)/build/walkthrough-home" SCHEDULER_WALKTHROUGH="$(CURDIR)/build/walkthrough" $(APP)/Contents/MacOS/Scheduler
	cat build/walkthrough/walkthrough.log

clean:
	rm -rf build .build Scheduler.xcodeproj
