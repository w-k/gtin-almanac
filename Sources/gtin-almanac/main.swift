import Compression
import Foundation

// Packs the filtered Open Food Facts extract into the two release files and
// reports their sizes. Input: a tab-separated file written by `extract.sql`, one product per line:
//
//   key  name  brand  kcal  protein  carbs  fat  is_ml  serving_g
//
// Output (little-endian):
//   Barcodes.bin       "SSBC", UInt16 version (2), UInt16 record size (20), UInt32 count, then `count`
//                      20-byte records sorted by barcode, binary-searched in a memory-mapped file:
//                        UInt64   barcode (EAN-13 as a number; UPC-A gets a leading 0; EAN-8 as is)
//                        Float16  kcal, protein, carbs, fat per 100 g/ml
//                        Float16  serving size in g/ml, or 0 when unknown
//                        UInt8    flags (bit 0: per 100 ml)
//                        UInt8    reserved
//   BarcodeNames.bin   "SSBN", UInt16 version (1), UInt16 block size (records per block), UInt32 block
//                      count, then (block count + 1) UInt32 offsets of each compressed block from the
//                      start of the block area, then the blocks. Block b holds the names of records
//                      b·size ..< (b+1)·size as UTF-8 "name\u{1F}brand\0" strings, LZFSE-compressed.
//
// Usage: gtin-almanac <extract.tsv> <output dir>

let blockSize = 256

struct Product {
    var code: UInt64
    var name: String
    var brand: String
    var kcal, protein, carbs, fat: Float
    var isMl: Bool
    var servingG: Float
}

func le<T: FixedWidthInteger>(_ value: T, into data: inout Data) {
    withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
}

func f16(_ value: Float, into data: inout Data) {
    le(Float16(value).bitPattern, into: &data)
}

func lzfse(_ data: Data) -> Data {
    let capacity = data.count + 4096
    var out = [UInt8](repeating: 0, count: capacity)
    let written = data.withUnsafeBytes { src in
        compression_encode_buffer(&out, capacity, src.bindMemory(to: UInt8.self).baseAddress!, data.count,
                                  nil, COMPRESSION_LZFSE)
    }
    precondition(written > 0, "LZFSE encode failed")
    return Data(out[0..<written])
}

func mb(_ bytes: Int) -> String { String(format: "%.1f MB", Double(bytes) / 1_000_000) }

let args = CommandLine.arguments
guard args.count == 3 else {
    FileHandle.standardError.write("usage: gtin-almanac <extract.tsv> <output dir>\n".data(using: .utf8)!)
    exit(2)
}
let input = URL(fileURLWithPath: args[1])
let outDir = URL(fileURLWithPath: args[2])

var products: [Product] = []
var rejected = 0
let text = try String(contentsOf: input, encoding: .utf8)
for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
    let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
    guard f.count == 9, let code = UInt64(f[0]),
          let kcal = Float(f[3]), let p = Float(f[4]), let c = Float(f[5]), let fat = Float(f[6]) else {
        rejected += 1
        continue
    }
    products.append(Product(code: code, name: f[1], brand: f[2], kcal: kcal, protein: p, carbs: c, fat: fat,
                            isMl: f[7] == "1", servingG: Float(f[8]) ?? 0))
}
products.sort { $0.code < $1.code }

var records = Data()
records.append(contentsOf: Array("SSBC".utf8))
le(UInt16(2), into: &records)
le(UInt16(20), into: &records)
le(UInt32(products.count), into: &records)
for product in products {
    le(product.code, into: &records)
    f16(product.kcal, into: &records)
    f16(product.protein, into: &records)
    f16(product.carbs, into: &records)
    f16(product.fat, into: &records)
    f16(product.servingG, into: &records)
    records.append(product.isMl ? 1 : 0)
    records.append(0)
}

var blocks: [Data] = []
var rawNames = 0
for start in stride(from: 0, to: products.count, by: blockSize) {
    var block = Data()
    for product in products[start..<min(start + blockSize, products.count)] {
        block.append(contentsOf: Array((product.name + "\u{1F}" + product.brand).utf8))
        block.append(0)
    }
    rawNames += block.count
    blocks.append(lzfse(block))
}
var names = Data()
names.append(contentsOf: Array("SSBN".utf8))
le(UInt16(1), into: &names)
le(UInt16(blockSize), into: &names)
le(UInt32(blocks.count), into: &names)
var offset: UInt32 = 0
for block in blocks {
    le(offset, into: &names)
    offset += UInt32(block.count)
}
le(offset, into: &names)
for block in blocks { names.append(block) }

try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
try records.write(to: outDir.appendingPathComponent("Barcodes.bin"))
try names.write(to: outDir.appendingPathComponent("BarcodeNames.bin"))

print("Products packed:   \(products.count)  (unparseable lines: \(rejected))")
print("Barcodes.bin:      \(mb(records.count))")
print("BarcodeNames.bin:  \(mb(names.count))  (\(mb(rawNames)) of names in \(blocks.count) blocks of \(blockSize))")
print("Total installed:   \(mb(records.count + names.count))")
