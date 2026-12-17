APP := build/Build/Products/Debug/Scheduler.app

.PHONY: test project app run clean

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

clean:
	rm -rf build .build Scheduler.xcodeproj
