#!/usr/bin/env bash
# Downloads the official Stockfish source + its NNUE networks and wires them into the Xcode project.
# Run once on your Mac before `xcodegen generate`:
#     ./scripts/fetch_stockfish.sh            # default: Stockfish 17.1
#     SF_TAG=sf_17 ./scripts/fetch_stockfish.sh
set -euo pipefail

SF_TAG="${SF_TAG:-sf_17.1}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/ChessLens/Engine/Stockfish"
NETS="$ROOT/ChessLens/Resources/NNUE"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "==> Cloning Stockfish ($SF_TAG)"
git clone --quiet --depth 1 --branch "$SF_TAG" https://github.com/official-stockfish/Stockfish.git "$TMP/sf"

echo "==> Downloading NNUE networks (≈ 110 MB)"
if ! ( cd "$TMP/sf/src" && make net ); then
  echo "    'make net' failed, downloading the networks named in evaluate.h directly"
  for name in $(grep -oE 'nn-[0-9a-f]{12}\.nnue' "$TMP/sf/src/evaluate.h" | sort -u); do
    curl -fL --retry 3 -o "$TMP/sf/src/$name" "https://tests.stockfishchess.org/api/nn/$name"
  done
fi
count=$(ls "$TMP/sf/src"/*.nnue 2>/dev/null | wc -l | tr -d ' ')
[ "$count" -ge 2 ] || { echo "Expected 2 NNUE files, found $count"; exit 1; }

echo "==> Installing sources into $DEST"
rm -rf "$DEST"
mkdir -p "$DEST" "$NETS"
cp -R "$TMP/sf/src" "$DEST/src"
cp "$TMP/sf/Copying.txt" "$DEST/Copying.txt" 2>/dev/null || true
rm -f "$NETS"/*.nnue
mv "$DEST/src"/*.nnue "$NETS/"
rm -f "$DEST/src/Makefile" "$DEST/src/.depend"

echo "==> Turning Stockfish's main() into stockfish_main() so the app can host it"
perl -0pi -e 's/\bint\s+main\s*\(/int stockfish_main(/' "$DEST/src/main.cpp"
grep -q "stockfish_main" "$DEST/src/main.cpp" || { echo "Failed to patch main.cpp"; exit 1; }

echo "==> Done. Networks:"
ls -lh "$NETS"/*.nnue
echo "Next: xcodegen generate && open ChessLens.xcodeproj"
