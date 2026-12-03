APP = build/Clamaster.app
RESOURCES = $(APP)/Contents/Resources
ICONSET = build/AppIcon.iconset
RENDER = build/render
# swiftc targets the host OS by default; pin the minimum that Info.plist declares.
TARGET = $(shell uname -m)-apple-macos13

.PHONY: app icons install clean

app: icons
	mkdir -p $(APP)/Contents/MacOS
	swiftc -O -target $(TARGET) -o $(APP)/Contents/MacOS/clamaster Sources/main.swift
	cp Info.plist $(APP)/Contents/Info.plist
	codesign --force --sign - $(APP)

icons: $(RENDER)
	mkdir -p $(RESOURCES) $(ICONSET)
	$(RENDER) assets/MenuBarIcon.svg 18 $(RESOURCES)/MenuBarIcon.png
	$(RENDER) assets/MenuBarIcon.svg 36 $(RESOURCES)/MenuBarIcon@2x.png
	for size in 16 32 128 256 512; do \
		$(RENDER) assets/AppIcon.svg $$size $(ICONSET)/icon_$${size}x$${size}.png; \
		$(RENDER) assets/AppIcon.svg $$((size * 2)) $(ICONSET)/icon_$${size}x$${size}@2x.png; \
	done
	iconutil -c icns $(ICONSET) -o $(RESOURCES)/AppIcon.icns

$(RENDER): Tools/render.swift
	mkdir -p build
	swiftc -O -o $(RENDER) Tools/render.swift

# pkill only sends SIGTERM, so wait for the old instance to exit before opening the new one.
# Otherwise open can hand the launch to the instance that's on its way out.
install: app
	@pkill -x clamaster || true
	@while pgrep -qx clamaster; do sleep 0.1; done
	rm -rf ~/Applications/Clamaster.app
	mkdir -p ~/Applications
	cp -R $(APP) ~/Applications/Clamaster.app
	open ~/Applications/Clamaster.app

clean:
	rm -rf build
