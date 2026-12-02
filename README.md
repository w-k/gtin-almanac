# gtin-almanac

A compact, monthly extract of [Open Food Facts](https://world.openfoodfacts.org): every product sold
in the **EU-27 or the UK** that has a valid barcode and complete nutrition, packed for fast offline
lookup on a phone. About 1.9 million products in 60 MB.

Each [release](../../releases) is tagged with the date of the Open Food Facts export it was built
from and contains:

| File | What it is |
|---|---|
| `Barcodes.bin` | 20-byte records sorted by barcode: kcal, protein, carbs and fat per 100 g/ml, serving size, g/ml flag. Memory-map it and binary-search. |
| `BarcodeNames.bin` | Product names and brands, LZFSE-compressed in blocks of 256 records. |
| `OpenFoodFacts.attribution.txt` | The attribution and licence notice, with the data date. |
| `SHA256SUMS` | Checksums of the three files above. |

The byte layout is documented at the top of [`Sources/gtin-almanac/main.swift`](Sources/gtin-almanac/main.swift).
Barcodes are stored as numbers: EAN-13 as is, UPC-A with a leading 0 (its EAN-13 form), EAN-8 as is.

## What is included

[`extract.sql`](extract.sql) keeps a product when all of these hold, and each release's notes list how
many products every step kept:

1. Sold in an EU-27 country or the UK, and not marked obsolete.
2. A valid EAN-13, EAN-8 or UPC-A barcode (check digit verified).
3. Energy, protein, carbohydrates and fat per 100 g or 100 ml all present.
4. Plausible values, and the energy matches the macros: 4·protein + 4·carbs + 9·fat lies within
   [0.80·kcal − 15, 1.12·kcal + 10].
5. A product name.

Where two products share a barcode, the more-scanned one is kept.

## Building

On macOS with Swift and DuckDB (`brew install duckdb`):

```sh
./build.sh                 # downloads the latest export (~8 GB), writes release/
./build.sh --reuse-export  # rebuilds from data/off-slim.parquet
```

A [monthly workflow](.github/workflows/release.yml) runs the build on the 3rd of each month and
publishes the release. A `HF_TOKEN` secret is optional; it avoids Hugging Face rate limits on the
download.

## Licence

**Data.** The releases are a derivative database of Open Food Facts, made available under the
[Open Database License (ODbL 1.0)](https://opendatacommons.org/licenses/odbl/1-0/). Individual
contents are under the [Database Contents License (DbCL 1.0)](https://opendatacommons.org/licenses/dbcl/1-0/).
Data © Open Food Facts contributors. If you use it, credit Open Food Facts and keep it under the ODbL.

**Code.** The scripts and the packer are under the [MIT License](LICENSE).

Nutrition values come from crowd-sourced labels and can be wrong. Check the package when it matters.
