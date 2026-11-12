.PHONY: probe

build/hid-probe: tools/hid-probe.swift
	mkdir -p build .build/ModuleCache
	xcrun swiftc -module-cache-path .build/ModuleCache tools/hid-probe.swift -o build/hid-probe

probe: build/hid-probe
	./build/hid-probe --vendor 0x0925 --product 0x1010

.PHONY: reader

build/hid-read: tools/hid-read.swift
	mkdir -p build .build/ModuleCache
	xcrun swiftc -module-cache-path .build/ModuleCache tools/hid-read.swift -o build/hid-read

reader: build/hid-read
	./build/hid-read

build/hid-led: tools/hid-led.swift
	mkdir -p build .build/ModuleCache
	xcrun swiftc -module-cache-path .build/ModuleCache tools/hid-led.swift -o build/hid-led

.PHONY: app run test

app:
	bash tools/build-app.sh

run: app
	open "build/HOS Board.app"

build/codec-tests: Sources/BoardPosition.swift Sources/BoardInput.swift Tests/CodecTests.swift
	mkdir -p build .build/ModuleCache
	xcrun swiftc -swift-version 5 -module-cache-path .build/ModuleCache Sources/BoardPosition.swift Sources/BoardInput.swift Tests/CodecTests.swift -o build/codec-tests

build/rules-tests: Sources/BoardPosition.swift Sources/ChessRules.swift Tests/RulesTests.swift
	mkdir -p build .build/ModuleCache
	xcrun swiftc -O -swift-version 5 -module-cache-path .build/ModuleCache Sources/BoardPosition.swift Sources/ChessRules.swift Tests/RulesTests.swift -o build/rules-tests

build/recorder-tests: Sources/BoardPosition.swift Sources/ChessRules.swift Sources/GameRecorder.swift Tests/RecorderTests.swift
	mkdir -p build .build/ModuleCache
	xcrun swiftc -O -swift-version 5 -module-cache-path .build/ModuleCache Sources/BoardPosition.swift Sources/ChessRules.swift Sources/GameRecorder.swift Tests/RecorderTests.swift -o build/recorder-tests

test: build/codec-tests build/rules-tests build/recorder-tests build/session-tests build/pgn-tests build/study-tests build/display-tests build/metadata-tests build/engine-tests build/library-tests build/cbh-reader build/arrow-tests build/arrow-input-tests build/chessup-tests build/board-transport-tests build/cloud-library-tests build/dropbox-auth-tests build/dropbox-sync-tests
	./build/codec-tests
	./build/rules-tests
	./build/recorder-tests
	./build/session-tests --session-file /tmp/hos-board-session-tests-$$$$/current.json
	./build/pgn-tests
	./build/study-tests
	./build/display-tests --session-file /tmp/hos-display-tests-$$$$/current.json
	./build/metadata-tests --session-file /tmp/hos-metadata-tests-$$$$/current.json
	./build/engine-tests
	./build/library-tests
	./build/arrow-tests
	./build/arrow-input-tests
	./build/chessup-tests
	./build/board-transport-tests
	./build/cloud-library-tests
	./build/dropbox-auth-tests
	./build/dropbox-sync-tests

build/chessup-tests: Sources/BoardPosition.swift Sources/ChessUpProtocol.swift Tests/ChessUpProtocolTests.swift
	mkdir -p build .build/ModuleCache
	xcrun swiftc -swift-version 5 -module-cache-path .build/ModuleCache $^ -o $@

build/board-transport-tests: Sources/BoardPosition.swift Sources/HIDTransport.swift Sources/BoardTransport.swift Tests/BoardTransportTests.swift
	mkdir -p build .build/ModuleCache
	xcrun swiftc -swift-version 5 -module-cache-path .build/ModuleCache $^ -framework IOKit -o $@

.PHONY: test-boards
test-boards: build/chessup-tests build/board-transport-tests
	./build/chessup-tests
	./build/board-transport-tests

build/arrow-tests: Sources/BoardInput.swift Sources/BoardArrow.swift Tests/ArrowTests.swift
	mkdir -p build .build/ModuleCache
	xcrun swiftc -swift-version 5 -module-cache-path .build/ModuleCache $^ -o $@

build/arrow-input-tests: Sources/BoardInput.swift Sources/BoardArrow.swift Sources/BoardArrowInput.swift Tests/ArrowInputTests.swift
	mkdir -p build .build/ModuleCache
	xcrun swiftc -swift-version 5 -module-cache-path .build/ModuleCache $^ -o $@

.PHONY: test-arrows
test-arrows: build/arrow-tests build/arrow-input-tests
	./build/arrow-tests
	./build/arrow-input-tests

build/pgn-tests: Sources/BoardPosition.swift Sources/ChessRules.swift Sources/GameRecorder.swift Sources/PGNGame.swift Tests/PGNTests.swift
	mkdir -p build .build/ModuleCache
	xcrun swiftc -O -swift-version 5 -module-cache-path .build/ModuleCache $^ -o $@

build/study-tests: Sources/BoardPosition.swift Sources/ChessRules.swift Sources/GameRecorder.swift Sources/PGNGame.swift Sources/GameStudy.swift Tests/StudyTests.swift
	mkdir -p build .build/ModuleCache
	xcrun swiftc -O -swift-version 5 -module-cache-path .build/ModuleCache $^ -o $@

build/rules-oracle: Sources/BoardPosition.swift Sources/ChessRules.swift Tests/RulesOracle.swift
	mkdir -p build .build/ModuleCache
	xcrun swiftc -O -swift-version 5 -module-cache-path .build/ModuleCache Sources/BoardPosition.swift Sources/ChessRules.swift Tests/RulesOracle.swift -o build/rules-oracle

# Optional developer check: install chess==1.11.2 into an isolated Python environment.
PYTHON ?= python3
.PHONY: check-reference
check-reference: build/rules-oracle
	$(PYTHON) tools/check-rules-reference.py build/rules-oracle

build/session-tests: Sources/BoardPosition.swift Sources/ChessRules.swift Sources/GameRecorder.swift Sources/GameSession.swift Tests/SessionTests.swift
	mkdir -p build .build/ModuleCache
	xcrun swiftc -O -swift-version 5 -module-cache-path .build/ModuleCache Sources/BoardPosition.swift Sources/ChessRules.swift Sources/GameRecorder.swift Sources/GameSession.swift Tests/SessionTests.swift -o build/session-tests

build/engine-tests: Sources/BoardPosition.swift Sources/ChessRules.swift Sources/EngineAnalysis.swift Sources/AnalysisGuidance.swift Tests/EngineTests.swift
	mkdir -p build .build/ModuleCache
	xcrun swiftc -O -swift-version 5 -module-cache-path .build/ModuleCache $^ -o $@

.PHONY: test-engine
test-engine: build/engine-tests
	./build/engine-tests

build/library-tests: Sources/BoardPosition.swift Sources/ChessRules.swift Sources/GameRecorder.swift Sources/PGNGame.swift Sources/CloudLibrary.swift Sources/GameLibrary.swift Sources/GameImport.swift Tests/LibraryTests.swift
	mkdir -p build .build/ModuleCache
	xcrun swiftc -O -swift-version 5 -module-cache-path .build/ModuleCache $^ -o $@

build/cbh-reader: tools/build-cbh-reader.sh tools/cbh-reader.mm $(wildcard Vendor/libcbh/src/* Vendor/libcbh/include/*)
	bash tools/build-cbh-reader.sh

.PHONY: test-library
test-library: build/library-tests build/cbh-reader
	./build/library-tests

build/display-tests: Sources/BoardPosition.swift Sources/ChessRules.swift Sources/GameRecorder.swift Sources/GameSession.swift Sources/PGNGame.swift Sources/CloudLibrary.swift Sources/GameLibrary.swift Tests/DisplayTests.swift
	mkdir -p build .build/ModuleCache
	xcrun swiftc -O -swift-version 5 -module-cache-path .build/ModuleCache $^ -o $@

.PHONY: test-display
test-display: build/display-tests
	./build/display-tests --session-file /tmp/hos-display-tests-$$$$/current.json

build/metadata-tests: Sources/BoardPosition.swift Sources/ChessRules.swift Sources/GameRecorder.swift Sources/GameSession.swift Sources/PGNGame.swift Sources/CloudLibrary.swift Sources/GameLibrary.swift Tests/MetadataTests.swift
	mkdir -p build .build/ModuleCache
	xcrun swiftc -O -swift-version 5 -module-cache-path .build/ModuleCache $^ -o $@

.PHONY: test-metadata
test-metadata: build/metadata-tests
	./build/metadata-tests --session-file /tmp/hos-metadata-tests-$$$$/current.json

build/cloud-library-tests: Sources/BoardPosition.swift Sources/ChessRules.swift Sources/GameRecorder.swift Sources/PGNGame.swift Sources/CloudLibrary.swift Sources/GameLibrary.swift Tests/CloudLibraryTests.swift
	mkdir -p build .build/ModuleCache
	xcrun swiftc -O -swift-version 5 -module-cache-path .build/ModuleCache $^ -o $@

build/dropbox-auth-tests: Sources/DropboxAuth.swift Tests/DropboxAuthTests.swift
	mkdir -p build .build/ModuleCache
	xcrun swiftc -swift-version 5 -module-cache-path .build/ModuleCache $^ -o $@

build/dropbox-sync-tests: Sources/BoardPosition.swift Sources/ChessRules.swift Sources/GameRecorder.swift Sources/PGNGame.swift Sources/CloudLibrary.swift Sources/GameLibrary.swift Sources/DropboxClient.swift Sources/DropboxSync.swift Tests/DropboxSyncTests.swift
	mkdir -p build .build/ModuleCache
	xcrun swiftc -O -swift-version 5 -module-cache-path .build/ModuleCache $^ -o $@

.PHONY: test-dropbox
test-dropbox: build/cloud-library-tests build/dropbox-auth-tests build/dropbox-sync-tests
	./build/cloud-library-tests
	./build/dropbox-auth-tests
	./build/dropbox-sync-tests

# Native iPad app. The existing macOS build is unchanged.
.PHONY: ios ios-device ios-usb ios-usb-check ios-open test-ios
ios:
	bash tools/build-ios.sh simulator

ios-device:
	bash tools/build-ios.sh device

# Direct HOS USB requires a paid Apple team with DriverKit provisioning.
ios-usb:
	bash tools/build-ios.sh usb

# Compile and package the USB app and driver without signing or installing.
ios-usb-check:
	bash tools/build-ios.sh usb-unsigned

ios-open:
	open HOSBoard.xcodeproj

# Supply a simulator shown by: xcrun simctl list devices available
# Example: make test-ios IOS_DESTINATION='platform=iOS Simulator,id=SIMULATOR_UDID'
IOS_DESTINATION ?= platform=iOS Simulator,name=iPad Pro 13-inch (M5)
test-ios:
	xcodebuild -project HOSBoard.xcodeproj -scheme HOSBoard-iPad -configuration Debug -derivedDataPath build/iOS -destination '$(IOS_DESTINATION)' CODE_SIGNING_ALLOWED=NO test
