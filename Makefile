export MACOSX_DEPLOYMENT_TARGET = 13.0
APP = target/Activity.app
CONTENTS = $(APP)/Contents

.PHONY: build test zip

build:
	cargo build --locked --release
	mkdir -p $(CONTENTS)/MacOS $(CONTENTS)/Resources
	cp mac/Info.plist $(CONTENTS)/
	cp mac/Activity.icns $(CONTENTS)/Resources/
	xcrun clang -fobjc-arc -Wall -O2 -Wl,-dead_strip mac/*.m target/release/libactivity.a -framework Cocoa -framework IOKit -F$$(xcrun --show-sdk-path)/System/Library/PrivateFrameworks -weak_framework NetworkStatistics -o $(CONTENTS)/MacOS/Activity
	strip -x $(CONTENTS)/MacOS/Activity
	codesign --force --sign - $(APP)

test:
	cargo test --locked
	cargo clippy --all-targets --locked -- -D warnings

zip: build
	ditto -c -k --keepParent $(APP) target/Activity.zip
