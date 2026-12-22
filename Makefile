build/Preview: Sources/main.swift Sources/Tracker.swift
	mkdir -p build
	swiftc -swift-version 5 -O $^ -o $@
