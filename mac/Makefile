SHELL := /bin/bash
ROOT := $(abspath ..)
CACHE := $(ROOT)/.cache
APP := build/macRC.app
MACRC_SIGN_IDENTITY ?= -
export MACRC_SIGN_IDENTITY
.PHONY: all daemon menu clean verify
all: daemon menu
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	cp build/macrcd menu-app/.build/release/macRCMenu "$(APP)/Contents/MacOS/"
	cp menu-app/Info.plist "$(APP)/Contents/Info.plist"
	codesign --force --sign "$$MACRC_SIGN_IDENTITY" "$(APP)/Contents/MacOS/macrcd"
	codesign --force --sign "$$MACRC_SIGN_IDENTITY" "$(APP)"
daemon:
	mkdir -p build "$(CACHE)/go-build" "$(CACHE)/go-mod"
	cd daemon && GOCACHE="$(CACHE)/go-build" GOMODCACHE="$(CACHE)/go-mod" go build -trimpath -ldflags='-s -w' -o ../build/macrcd ./cmd/macrcd
menu:
	cd menu-app && CLANG_MODULE_CACHE_PATH="$(CACHE)/clang" swift build -c release --disable-sandbox --scratch-path .build
verify:
	cd daemon && GOCACHE="$(CACHE)/go-build" GOMODCACHE="$(CACHE)/go-mod" go test ./...
clean:
	rm -rf build menu-app/.build
