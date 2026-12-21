.PHONY: test build run sample

test:
	swift test

build:
	./scripts/build-app.sh release

run:
	./scripts/build-app.sh release
	open "dist/YouTube DL Viewer.app"

sample:
	./scripts/make-sample-archive.sh

ios:
	./scripts/build-ios.sh
