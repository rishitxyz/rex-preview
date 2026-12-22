build/Preview: Sources/main.swift Sources/Tracker.swift Sources/TerminalSnapshot.swift
	mkdir -p build
	swiftc -swift-version 5 -O $^ -o $@
