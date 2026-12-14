#!/usr/bin/env bash
# One starting spot for every benchmark run.
#
# The title keeps a versioned file per save slot under
#   <LARP_HOME>/data/<profile>/saves/<slot>/<player>/{SARC0000~…,SARC0015~…}/v<N>/{0,1,manifest}
# where SARC0000 is the manual save and SARC0015 the autosave. A run ends by
# writing SARC0015's next version, so the next "continue" starts wherever the
# last one stopped - which is why two runs could never be compared.
#
# `capture` freezes the current tree as the golden state; `restore` puts it
# back before a launch, deleting whatever versions a run added. The launcher
# calls `restore` itself, so nothing has to be remembered.
#
# Never touches anything outside <LARP_HOME>/data/<profile>/saves.
#
# The golden tree and this script are for bench resets only: the player's own
# snapshots live in save-safe (zx-save-safe.sh) and are never touched here.
set -euo pipefail

# The live data (saves, settings, logs) is larp's: %LOCALAPPDATA%\larp\data, the
# default of LARP_DATA_DIR (the launchers set no home variable). The golden tree
# stays where it was captured, under victory.
VICTORY="${VICTORY_DIR:-/mnt/c/Users/ZorionTen/AppData/Local/victory}"
LARP_HOME="${LARP_HOME_DIR:-/mnt/c/Users/ZorionTen/AppData/Local/larp}"
DATA="$LARP_HOME/data"
[ -d "$DATA" ] || { echo "zx-save: no data directory at $DATA" >&2; exit 1; }
PROFILE=$(find "$DATA" -maxdepth 1 -mindepth 1 -type d -name '[0-9A-F]*' | head -1)
[ -n "$PROFILE" ] || { echo "zx-save: no profile directory under $DATA" >&2; exit 1; }
SAVES="$PROFILE/saves"
GOLDEN="$VICTORY/save-golden"

case "${1:-}" in
capture)
    [ -d "$SAVES" ] || { echo "zx-save: no saves at $SAVES" >&2; exit 1; }
    # The tree is saves/<slot>/<player>/{assets}/v<N>. A capture without a slot
    # directory is a flattened tree: restoring it is what made the game report
    # no saved games once, so refuse it rather than freeze a broken state.
    if ! find "$SAVES" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*' | grep -q .; then
        echo "zx-save: no slot directory under $SAVES - refusing to capture a flattened tree" >&2
        exit 1
    fi
    rm -rf "$GOLDEN"
    mkdir -p "$GOLDEN"
    rsync -a --delete "$SAVES/" "$GOLDEN/"
    echo "zx-save: captured the starting spot ($(find "$GOLDEN" -type f | wc -l) files, $(du -sh "$GOLDEN" | cut -f1))"
    ;;
restore)
    [ -d "$GOLDEN" ] || { echo "zx-save: nothing captured yet, launching as it is"; exit 0; }
    rsync -a --delete "$GOLDEN/" "$SAVES/"
    echo "zx-save: restored the starting spot"
    ;;
status)
    [ -d "$GOLDEN" ] && echo "golden: $(find "$GOLDEN" -type f | wc -l) files" || echo "golden: none"
    echo "live:   $(find "$SAVES" -type f 2>/dev/null | wc -l) files"
    diff -rq "$GOLDEN" "$SAVES" 2>/dev/null | head -5 || true
    ;;
*)
    echo "usage: $0 capture|restore|status" >&2
    exit 64
    ;;
esac
