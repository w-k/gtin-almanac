#!/bin/bash
# Build a release of the barcode → nutrition extract from the latest Open Food Facts export.
#
#   ./build.sh                 # download the latest export, filter, pack into release/
#   ./build.sh --reuse-export  # rebuild from the slim export already in data/
#
# Steps: download the Open Food Facts Parquet export (one ~8 GB request, resumable) → keep only the
# columns the filter needs (data/off-slim.parquet, ~220 MB) → filter with extract.sql (EU-27 + UK,
# valid GTIN, complete and consistent nutrition, a name) → pack → write release/ with the two data
# files, the attribution, the filter report and SHA256SUMS. release/TAG holds the data date, which is
# also the release tag.
#
# Needs: macOS (the packer uses Apple's LZFSE), Swift, duckdb (brew install duckdb), curl.
# Data: Open Food Facts, https://world.openfoodfacts.org — database ODbL 1.0, contents DbCL 1.0.
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(pwd)"
DATA="$ROOT/data"
OUT="$ROOT/release"
URL="https://huggingface.co/datasets/openfoodfacts/product-database/resolve/main/food.parquet?download=true"
mkdir -p "$DATA"

if [ "${1:-}" != "--reuse-export" ]; then
  echo "Downloading the Open Food Facts export…"
  AUTH=()
  # Hugging Face rate-limits anonymous clients; a token (HF_TOKEN) avoids it but isn't required.
  [ -n "${HF_TOKEN:-}" ] && AUTH=(-H "Authorization: Bearer $HF_TOKEN")
  for attempt in 1 2 3 4 5; do
    curl -fL -C - --retry 5 --retry-delay 60 ${AUTH[@]+"${AUTH[@]}"} -o "$DATA/food.parquet" "$URL" && break
    echo "Download attempt $attempt failed; retrying in 3 minutes."
    sleep 180
  done
  [ -s "$DATA/food.parquet" ] || { echo "Download failed." >&2; exit 1; }

  echo "Keeping the columns the filter needs…"
  (cd "$DATA" && duckdb -no-agent -c "
    COPY (
      SELECT code, lang, brands, countries_tags, product_quantity_unit, serving_quantity, serving_size,
             nutrition_data_per, obsolete, unique_scans_n, popularity_key, product_name,
             list_filter(nutriments, lambda x: x.name IN ('energy-kcal','energy-kj','energy','proteins','carbohydrates','fat')) AS nut
      FROM 'food.parquet'
    ) TO 'off-slim.parquet' (FORMAT parquet, COMPRESSION zstd);")
  rm -f "$DATA/food.parquet"
fi
[ -s "$DATA/off-slim.parquet" ] || { echo "No export in $DATA; run without --reuse-export." >&2; exit 1; }

echo "Filtering…"
REPORT="$(cd "$DATA" && duckdb -no-agent < "$ROOT/extract.sql")"

echo "Packing…"
swift build -c release --package-path "$ROOT" >/dev/null
rm -rf "$OUT" && mkdir -p "$OUT"
PACK="$("$ROOT/.build/release/gtin-almanac" "$DATA/eu-products.tsv" "$OUT")"

DATE="$(date -u -r "$DATA/off-slim.parquet" +%Y-%m-%d)"
echo "$DATE" > "$OUT/TAG"
cat > "$OUT/OpenFoodFacts.attribution.txt" <<ATTR
Barcode data: Open Food Facts (openfoodfacts.org), available under the Open Database License (ODbL 1.0); individual contents under the Database Contents License (DbCL 1.0). This extract (EU-27 + UK products with complete nutrition, https://github.com/w-k/gtin-almanac) is a derivative database also available under the ODbL.
Data date: $DATE
ATTR
cat > "$OUT/REPORT.md" <<MD
Open Food Facts export of **$DATE**, filtered to EU-27 + UK products with complete, consistent
nutrition. Compare the counts with the previous release: a large drop usually means the export's
format changed, not that products disappeared.

## Filter steps and coverage

$REPORT

## Packed files

\`\`\`
$PACK
\`\`\`

Data © Open Food Facts contributors, [ODbL 1.0](https://opendatacommons.org/licenses/odbl/1-0/);
contents [DbCL 1.0](https://opendatacommons.org/licenses/dbcl/1-0/).
MD
(cd "$OUT" && shasum -a 256 Barcodes.bin BarcodeNames.bin OpenFoodFacts.attribution.txt > SHA256SUMS)
echo "Built release $DATE in $OUT:"
echo "$PACK"
