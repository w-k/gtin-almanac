// swift-tools-version: 6.0
import PackageDescription

// The packer: reads the tab-separated extract that `extract.sql` writes and packs it into
// Barcodes.bin and BarcodeNames.bin (format in Sources/gtin-almanac/main.swift).
let package = Package(
    name: "gtin-almanac",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "gtin-almanac", path: "Sources/gtin-almanac")
    ]
)
