#!/bin/sh
# One-time download of Spirit-PTCGO card art (~1.8 GB) to the host, pinned to the same
# commit as the Dockerfile. Data only: nothing downloaded here is executed.
set -eu
SHA=633f5e073b2a89a8c9b4357c59d3cb4a4f36b9be
DEST="${SPIRIT_ASSETS_DIR:-$HOME/ptcgo-test-server/spirit-assets}"

if [ -d "$DEST/.git" ]; then
    if [ "$(git -C "$DEST" rev-parse HEAD 2>/dev/null)" = "$SHA" ] \
       && [ -z "$(git -C "$DEST" status --porcelain)" ] \
       && [ -d "$DEST/spirit/assets/cards" ]; then
        echo "Already complete: $DEST/spirit/assets/cards"
        exit 0
    fi
    echo "Incomplete or modified checkout in $DEST; re-running checkout at $SHA..."
    git -C "$DEST" sparse-checkout set --cone spirit/assets/cards
    git -C "$DEST" checkout --detach "$SHA"
else
    mkdir -p "$DEST"
    git clone --filter=blob:none --no-checkout https://github.com/Bratah123/Spirit-PTCGO.git "$DEST"
    git -C "$DEST" sparse-checkout set --cone spirit/assets/cards
    git -C "$DEST" checkout --detach "$SHA"
fi

if [ -n "$(git -C "$DEST" status --porcelain)" ] || [ ! -d "$DEST/spirit/assets/cards" ]; then
    echo "ERROR: checkout incomplete" >&2
    exit 1
fi
echo "Done: $(du -sh "$DEST/spirit/assets/cards" | cut -f1) in $DEST/spirit/assets/cards"
