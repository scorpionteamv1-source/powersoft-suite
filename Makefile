# Powersoft Suite — local build (macOS + Xcode CLT).
MOD   ?= Powersoft
SDK   := $(shell xcrun --sdk iphoneos --show-sdk-path)
MIN   := 13.0
OUT   := $(MOD).dylib
DOBBY_URL := https://github.com/jmpews/Dobby/releases/download/latest/dobby-iphoneos-all.tar.gz

deps:
	@mkdir -p deps libs include
	curl -fsSL -o deps/dobby.tgz "$(DOBBY_URL)"
	tar -xzf deps/dobby.tgz -C deps
	cp deps/build/iphoneos/arm64/libdobby.a libs/libdobby.a
	cp deps/build/iphoneos/dobby.h include/dobby.h
	@lipo -info libs/libdobby.a

$(OUT): src/Tweak.mm src/Game.mm src/powersoft.mm src/gallery_lua.h src/brand.h
	clang++ -arch arm64 -isysroot "$(SDK)" -miphoneos-version-min=$(MIN) \
	  -dynamiclib -O2 -std=c++17 -fobjc-arc -fblocks -fvisibility=hidden \
	  -install_name @executable_path/Frameworks/$(OUT) \
	  -framework Foundation -framework UIKit -framework QuartzCore -framework CoreGraphics \
	  -Isrc -Iinclude -lz \
	  src/Tweak.mm src/Game.mm src/powersoft.mm \
	  -Llibs -ldobby -o $(OUT)
	codesign -s - --force $(OUT)
	@lipo -info $(OUT)
	@otool -D $(OUT)
	@ls -lh $(OUT)

clean:
	rm -f $(OUT)
	rm -rf deps libs include

.PHONY: deps clean
