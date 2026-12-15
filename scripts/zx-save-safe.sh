#!/usr/bin/env bash
# The player's own saves, kept somewhere no launcher writes.
#
# Every bench launcher mirrors the golden tree over the live saves at each start
# (`zx-save-reset.sh restore`, `robocopy /MIR`), so anything earned by playing is
# gone at the next launch. `save` takes a copy of the live tree out of their
# reach; `restore` puts a chosen snapshot back between runs.
#
# The store is the only thing that outlives a run, and this script is its only
# writer: `save` adds a snapshot and `restore` only reads one (after adding a
# pre-restore copy of the live tree, so a restore can itself be undone). No
# other script reads or writes the store, and the bench harness and ZZZ never
# look at it.
#
# Never touches anything outside <LARP_HOME>/data/<profile>/saves and the store;
# never touches save-golden*; never rsyncs into a finished snapshot.
#
# `save` and `restore` are serialised by an exclusive lock on <store>/.lock, held
# from the running-process check through the copy, the manifest and the rename:
# two invocations cannot pick the same snapshot name, and a save cannot certify a
# tree a restore is still writing. A second writer refuses at once instead of
# waiting, so a launcher never hangs behind a stuck copy.
#
# The lock is a directory, not a flock: the ZeeX launcher writes the same store and
# its runtime has no flock, so both tools agree on one rule - `mkdir` succeeds or
# the lock is held - and a `pid` file inside names the holder. A lock older than
# ten minutes is stale (its writer died) and is broken, with a line saying so.
set -euo pipefail

# The live data (saves, settings, logs) is larp's: %LOCALAPPDATA%\larp\data, the
# default of LARP_DATA_DIR (the launchers set no home variable). The store sits
# beside the golden tree, under victory.
VICTORY="${VICTORY_DIR:-/mnt/c/Users/ZorionTen/AppData/Local/victory}"
LARP_HOME="${LARP_HOME_DIR:-/mnt/c/Users/ZorionTen/AppData/Local/larp}"
DATA="$LARP_HOME/data"
[ -d "$DATA" ] || { echo "zx-save-safe: no data directory at $DATA" >&2; exit 1; }
PROFILE=$(find "$DATA" -maxdepth 1 -mindepth 1 -type d -name '[0-9A-F]*' | head -1)
[ -n "$PROFILE" ] || { echo "zx-save-safe: no profile directory under $DATA" >&2; exit 1; }
SAVES="$PROFILE/saves"
SAFE="${ZX_SAFE:-$VICTORY/save-safe}"
# Overridable so the save/restore path can be exercised while the title is up;
# the default is the one the other scripts use.
TASKLIST="${TASKLIST:-/mnt/c/Windows/System32/tasklist.exe}"

running() {
    # One shared definition, deliberately broad: the build churns through
    # numbered binaries (deploy copies ZX2.exe today, and a rebuild leaves
    # ZX3.exe and friends behind), so a narrow pattern would miss the very
    # process it is meant to catch. Case-insensitive, because tasklist reports
    # the on-disk name.
    #
    # A guard that cannot run is a closed gate, not an open one: a failed
    # tasklist used to read as "0 running" and both writers went on against a
    # live tree. So the check reports its own status (2) and callers refuse.
    local out n
    out=$("$TASKLIST" /FO CSV 2>/dev/null) || return 2
    n=$(printf '%s\n' "$out" | grep -icE '"zx[0-9a-z_-]*\.exe"' || true)
    printf '%s' "${n:-0}"
}

# A snapshot taken while the title runs is a torn one: it writes SARC0015's next
# version as it plays, so half the files would be from one moment and half from
# another. Both writers refuse instead.
need_stopped() {
    local n
    n=$(running) || {
        echo "zx-save-safe: the running-process check could not be made ($TASKLIST failed) - refusing to touch the live saves" >&2
        exit 1
    }
    if [ "${n:-0}" -gt 0 ]; then
        echo "zx-save-safe: ZX.exe is running ($n) - the live saves are being written, stop it first" >&2
        exit 1
    fi
}

# The store must sit outside the live tree and the live tree outside the store:
# if either nested in the other, a snapshot would hold a snapshot, and a restore
# would move or delete the very store it is restoring from. Checked on resolved
# paths, both ways, before anything is written.
need_distinct() {
    local safe saves
    safe=$(realpath -m -- "$SAFE") ||
        { echo "zx-save-safe: cannot resolve the store path $SAFE" >&2; exit 1; }
    saves=$(realpath -m -- "$SAVES") ||
        { echo "zx-save-safe: cannot resolve the live saves path $SAVES" >&2; exit 1; }
    case "$safe/" in
        "$saves"/*)
            echo "zx-save-safe: the store $SAFE is $SAVES itself or inside it - refusing" >&2
            exit 1
            ;;
    esac
    case "$saves/" in
        "$safe"/*)
            echo "zx-save-safe: the live saves $SAVES are inside the store $SAFE - refusing" >&2
            exit 1
            ;;
    esac
}

# One writer at a time, across the running check, the copy, the manifest and the
# rename. Without it two saves in the same minute pick one name and the second
# `mv` lands inside the first's finished snapshot, silently mutating it.
#
# A directory, because the ZeeX launcher shares this store and has no flock: the
# lock is held while <store>/.lock exists, and `pid` inside it names the writer.
# Ten minutes without a release means the writer died; that lock is broken and the
# line says so, because a stale lock would otherwise block every later run.
LOCK_DIR=""
cleanup() {
    rm -rf "$SAFE/.incoming-$$"
    if [ -n "${stage:-}" ]; then rm -rf "$stage"; fi
    if [ -n "${LOCK_DIR:-}" ]; then rm -rf "$LOCK_DIR"; fi
}

lock_store() {
    local lock="$SAFE/.lock" age holder
    mkdir -p "$SAFE"
    if mkdir "$lock" 2>/dev/null; then
        printf '%s\n' "$$" > "$lock/pid"
        LOCK_DIR=$lock
        trap cleanup EXIT
        return 0
    fi
    # A file (or a symlink, never followed) at .lock is the old flock-based tool's
    # lock: it cannot belong to a live writer of the mkdir scheme, so break it at
    # once instead of waiting ten minutes.
    if [ -L "$lock" ] || { [ -e "$lock" ] && [ ! -d "$lock" ]; }; then
        rm -f "$lock"
        if mkdir "$lock" 2>/dev/null; then
            printf '%s\n' "$$" > "$lock/pid"
            LOCK_DIR=$lock
            trap cleanup EXIT
            echo "zx-save-safe: broke a legacy lock file at $lock" >&2
            return 0
        fi
        echo "zx-save-safe: another save or restore holds $lock - refusing to run a second writer" >&2
        exit 1
    fi
    # The directory's age is read on its own: a missing pid file must never make
    # an old lock look fresh. Only a real directory reaches here.
    age=$(( $(date +%s) - $(stat -c %Y "$lock" 2>/dev/null || date +%s) ))
    if [ "$age" -gt 600 ]; then
        holder=$(tr -d '[:space:]' 2>/dev/null < "$lock/pid" || true)
        # A readable pid that is still alive keeps its lock, however old it is.
        if [ -n "$holder" ] && [[ $holder =~ ^[0-9]+$ ]] && [ "$holder" -gt 0 ] &&
            kill -0 "$holder" 2>/dev/null; then
            echo "zx-save-safe: another save or restore is running (pid $holder) - refusing to run a second writer" >&2
            exit 1
        fi
        if [ -d "$lock" ] && [ ! -L "$lock" ]; then rm -rf "$lock"; else rm -f "$lock"; fi
        if mkdir "$lock" 2>/dev/null; then
            printf '%s\n' "$$" > "$lock/pid"
            LOCK_DIR=$lock
            trap cleanup EXIT
            echo "zx-save-safe: broke a stale lock at $lock (${age}s old${holder:+, pid $holder})" >&2
            return 0
        fi
    fi
    echo "zx-save-safe: another save or restore holds $lock - refusing to run a second writer" >&2
    exit 1
}

# The manifest is not counted or hashed: it is written last and cannot hash
# itself. Everything else in a snapshot is.
files() { find "$1" -type f ! -name manifest.txt | wc -l; }
bytes() { find "$1" -type f ! -name manifest.txt -printf '%s\n' | awk '{ s += $1 } END { print s + 0 }'; }

# source, timestamp, file count, total bytes, then one sha256sum line per file
# with relative paths, so a snapshot can be checked without the live tree.
write_manifest() {
    local dir=$1 src=$2 stamp=$3
    {
        echo "source: $src"
        echo "created: $stamp"
        echo "files: $(files "$dir")"
        echo "bytes: $(bytes "$dir")"
        ( cd "$dir" && find . -type f ! -name manifest.txt -printf '%P\0' | LC_ALL=C sort -z |
            while IFS= read -r -d '' f; do sha256sum -- "$f"; done )
    } > "$dir/manifest.txt"
}

# A directory without a manifest is not a snapshot: `list` marks it invalid and
# `restore` refuses it. Restoring a corrupt snapshot is worse than restoring
# nothing, so every listed hash is checked before anything is written.
verify_snapshot() {
    local dir=$1 mf="$1/manifest.txt" src stamp n b scope hashed line hash rel got
    [ -d "$dir" ] || { echo "no snapshot at $dir"; return 1; }
    [ -f "$mf" ] || { echo "no manifest.txt - not a finished snapshot"; return 1; }
    src=$(sed -n 's/^source: //p' "$mf")
    stamp=$(sed -n 's/^created: //p' "$mf")
    n=$(sed -n 's/^files: //p' "$mf")
    b=$(sed -n 's/^bytes: //p' "$mf")
    scope=$(sed -n 's/^scope: //p' "$mf")
    hashed=$(grep -c '^[0-9a-f]\{64\}  ' "$mf" || true)
    { [ -n "$src" ] && [ -n "$stamp" ] && [ -n "$n" ] && [ -n "$b" ]; } ||
        { echo "manifest.txt has no source/created/files/bytes header"; return 1; }
    # The launcher writes per-container snapshots and tags them with a scope line;
    # this script writes whole trees and has none. Any other scope is a manifest
    # this script does not understand, so it is refused rather than half-read.
    if [ -n "$scope" ]; then
        case $scope in
            container=?*) ;;
            *) echo "manifest has a scope this script does not know: $scope"; return 1 ;;
        esac
    fi
    [ "$hashed" -eq "$n" ] || { echo "manifest says $n files but lists $hashed hashes"; return 1; }
    [ "$(files "$dir")" -eq "$n" ] ||
        { echo "manifest says $n files, the snapshot holds $(files "$dir")"; return 1; }
    [ "$(bytes "$dir")" -eq "$b" ] ||
        { echo "manifest says $b bytes, the snapshot holds $(bytes "$dir")"; return 1; }
    local hash_re='^[0-9a-f]{64}  .+$' header_re='^[A-Za-z][A-Za-z0-9_.-]*:.*$'
    while IFS= read -r line; do
        if [[ $line =~ $hash_re ]]; then
            hash=${line:0:64}
            rel=${line:66}
        elif [[ $line =~ $header_re ]]; then
            # Header lines are `key: value` (source, created, files, bytes, scope,
            # title, and any future key). They are metadata, never file entries,
            # so a title with spaces or colons is harmless.
            continue
        elif [ -z "$line" ]; then
            # A blank line is skipped by the launcher's reader too, so the two
            # verifiers agree on what a manifest may hold.
            continue
        else
            echo "manifest has a line this script does not understand: $line"; return 1
        fi
        # The manifest is plain text in the store; a hand-edited or corrupted one
        # could name anything on the box. Only relative paths that stay inside
        # the snapshot are used, so nothing outside it is ever read or trusted.
        case $rel in
            /*) echo "manifest lists an absolute path: $rel"; return 1 ;;
        esac
        case /$rel/ in
            */../*) echo "manifest lists a path with .. in it: $rel"; return 1 ;;
        esac
        [ -f "$dir/$rel" ] || { echo "listed file is missing: $rel"; return 1; }
        got=$(cd "$dir" && sha256sum -- "$rel" || true)
        got=${got%%  *}
        [ "$got" = "$hash" ] || { echo "hash differs: $rel"; return 1; }
    done < "$mf"
    return 0
}

# The scope a launcher snapshot carries (empty for this script's whole-tree ones).
snapshot_scope() {
    sed -n 's/^scope: container=//p' "$1/manifest.txt" 2>/dev/null | head -1
}

# Oldest first, newest last: creation time decides, the name only breaks ties,
# so a pre-restore copy made just after a save cannot sort behind the save just
# because "-prerestore" sorts after "-2". Only timestamp-named directories are
# snapshots: kept restore-old-* trees have no manifest and are not listed.
snapshots() {
    [ -d "$SAFE" ] || return 0
    find "$SAFE" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*' -printf '%T@ %f\0' 2>/dev/null |
        LC_ALL=C sort -z -k1,1n -k2 | cut -z -d' ' -f2- | tr '\0' '\n'
}

latest() { snapshots | tail -1; }

# Two saves inside one minute would collide on the timestamp; suffix instead of
# ever moving a snapshot onto a name that already exists.
unique_name() {
    local base=$1 cand=$1 n=2
    while [ -e "$SAFE/$cand" ]; do cand="$base-$n"; n=$((n + 1)); done
    printf '%s' "$cand"
}

# Copy the live tree into a temporary sibling, write its manifest there, then
# move it into place: a half-written snapshot never appears to exist, and no
# rsync ever lands in a finished one. Prints the snapshot name.
make_snapshot() {
    local stamp base name tmp
    stamp=$(date -u +%Y%m%dT%H%MZ)
    base=${1:-$stamp}
    mkdir -p "$SAFE"
    tmp="$SAFE/.incoming-$$"
    rm -rf "$tmp"
    mkdir -p "$tmp"
    rsync -a --delete --exclude=manifest.txt "$SAVES/" "$tmp/"
    write_manifest "$tmp" "$SAVES" "$stamp"
    name=$(unique_name "$base")
    mv "$tmp" "$SAFE/$name"
    printf '%s' "$name"
}

case "${1:-}" in
save)
    need_distinct
    lock_store
    need_stopped
    [ -d "$SAVES" ] || { echo "zx-save-safe: no saves at $SAVES" >&2; exit 1; }
    # The tree is saves/<slot>/<player>/…. A snapshot without a slot directory
    # is a flattened tree, which the loader reports as no saved games; refuse it
    # rather than keep a broken state that looks like a backup.
    if [ -z "$(find "$SAVES" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*' -print -quit)" ]; then
        echo "zx-save-safe: no slot directory under $SAVES - refusing to snapshot a flattened tree" >&2
        exit 1
    fi
    name=$(make_snapshot)
    echo "zx-save-safe: saved $name ($(files "$SAFE/$name") files, $(du -sh "$SAFE/$name" | cut -f1)) into $SAFE"
    ;;
restore)
    need_distinct
    lock_store
    need_stopped
    want=${2:-latest}
    if [ "$want" = latest ]; then
        name=$(latest)
        [ -n "$name" ] || { echo "zx-save-safe: no snapshot under $SAFE yet - nothing to restore" >&2; exit 1; }
    else
        name=$(basename -- "$want")
        [ -d "$SAFE/$name" ] || { echo "zx-save-safe: no snapshot named $name under $SAFE" >&2; exit 1; }
    fi
    reason=$(verify_snapshot "$SAFE/$name") ||
        { echo "zx-save-safe: $name is invalid ($reason) - refusing to restore it" >&2; exit 1; }
    # A per-container snapshot holds one container out of the tree. Restoring it
    # over the whole tree would wipe every other container, so this script does
    # not do it: the launcher restores those, in the slot they came from.
    if [ -n "$(snapshot_scope "$SAFE/$name")" ]; then
        echo "zx-save-safe: $name is a per-container snapshot - the ZeeX launcher restores those; this script restores whole trees only" >&2
        exit 1
    fi
    stage=""
    if [ -d "$SAVES" ]; then
        pre=$(make_snapshot "$name-prerestore")
        echo "zx-save-safe: pre-restore copy $pre ($(files "$SAFE/$pre") files) - restore it to undo this"
    else
        echo "zx-save-safe: no live saves at $SAVES - creating them, nothing to copy aside"
    fi
    # The live tree is built in a temp sibling and swapped in by rename, never
    # written in place: an interrupted rsync used to leave it torn, the one place
    # this script broke its own "never half-written" rule. The tree it replaces
    # is kept and this script never deletes it.
    # The manifest is this script's own metadata and stays in the store: it is
    # never written into the live tree.
    parent=$(dirname -- "$SAVES")
    base=$(basename -- "$SAVES")
    stamp=$(date -u +%Y%m%dT%H%M%SZ)
    stage="$parent/.$base.incoming-$$"
    rm -rf "$stage"
    mkdir -p "$parent" "$stage"
    rsync -a --delete --exclude=manifest.txt "$SAFE/$name/" "$stage/"
    moved=""
    outside_store=""
    if [ -e "$SAVES" ]; then
        # The kept tree must sit on the same filesystem as $SAVES so the swap is
        # a rename, never a copy. When the store shares that filesystem it lives
        # there (only this script writes the store, so no consumer sweeps it);
        # otherwise fall back to a dot-named sibling, which has no "saves"
        # substring and matches neither profile discovery ([0-9A-F]*) nor the
        # slot filter ([0-9]*), so full-data consumers ignore it too.
        if [ "$(stat -c %d "$SAVES")" = "$(stat -c %d "$SAFE")" ]; then
            old="$SAFE/restore-old-$stamp"
            suffix=2
            while [ -e "$old" ]; do old="$SAFE/restore-old-$stamp-$suffix"; suffix=$((suffix + 1)); done
        else
            old="$parent/.restore-old-$stamp"
            suffix=2
            while [ -e "$old" ]; do old="$parent/.restore-old-$stamp-$suffix"; suffix=$((suffix + 1)); done
            outside_store=" (outside the store because the store is on another filesystem)"
        fi
        mv "$SAVES" "$old" || {
            rm -rf "$stage"
            echo "zx-save-safe: could not move $SAVES aside - nothing was written, live saves untouched" >&2
            exit 1
        }
        moved=1
    fi
    if ! mv "$stage" "$SAVES"; then
        rm -rf "$stage"
        if [ -n "$moved" ]; then
            if mv "$old" "$SAVES"; then
                echo "zx-save-safe: could not move the restored tree into $SAVES - the old live tree was put back" >&2
            else
                echo "zx-save-safe: could not move the restored tree into $SAVES, and could not put the old tree back - it is at $old" >&2
            fi
        else
            echo "zx-save-safe: could not move the restored tree into $SAVES - nothing was written" >&2
        fi
        exit 1
    fi
    if [ -n "$moved" ]; then
        echo "zx-save-safe: old live tree kept at $old$outside_store - delete it yourself when the restore is good"
    fi
    echo "zx-save-safe: restored $name ($(files "$SAFE/$name") files) into $SAVES"
    ;;
list)
    [ -d "$SAFE" ] || { echo "zx-save-safe: no store at $SAFE yet - nothing saved"; exit 0; }
    newest=$(latest)
    any=0
    while IFS= read -r n; do
        any=1
        d="$SAFE/$n"
        when=$(date -u -d "@$(stat -c %Y "$d")" +'%Y-%m-%d %H:%MZ')
        title=$(sed -n 's/^title: //p' "$d/manifest.txt" 2>/dev/null | head -1)
        label=""
        if [ -n "$title" ]; then label="  title: $title"; fi
        mark=""
        [ "$n" = "$newest" ] && mark=" (latest)"
        case $n in *-prerestore*) mark="$mark (pre-restore copy)" ;; esac
        # A launcher snapshot holds one container and is not this script's to restore.
        if [ -n "$(snapshot_scope "$d")" ]; then mark="$mark (one container, the launcher restores it)"; fi
        if reason=$(verify_snapshot "$d"); then
            echo "zx-save-safe: $n  $when$label  $(sed -n 's/^files: //p' "$d/manifest.txt") files  $(du -sh "$d" | cut -f1)$mark"
        else
            echo "zx-save-safe: $n  $when$label  INVALID - $reason$mark"
        fi
    done < <(snapshots)
    [ "$any" -eq 1 ] || echo "zx-save-safe: no snapshots in $SAFE yet"
    ;;
status)
    echo "zx-save-safe: store $SAFE"
    [ -d "$SAFE" ] || { echo "zx-save-safe: no store yet - nothing saved"; exit 0; }
    echo "zx-save-safe: $(snapshots | wc -l) snapshots"
    newest=$(latest)
    if [ -n "$newest" ]; then
        snap="$SAFE/$newest"
        if reason=$(verify_snapshot "$snap"); then
            echo "zx-save-safe: latest $newest ($(sed -n 's/^files: //p' "$snap/manifest.txt") files)"
        else
            echo "zx-save-safe: latest $newest is INVALID ($reason)"
        fi
        if [ ! -d "$SAVES" ]; then
            echo "zx-save-safe: live $SAVES is missing"
        elif [ -n "$(snapshot_scope "$snap")" ]; then
            # One container against the whole tree: a path diff would say nothing.
            echo "zx-save-safe: latest is one container ($(snapshot_scope "$snap")) - the launcher restores it"
        else
            # By content: the manifest exists only in the store, and the two
            # roots' own times always differ.
            changes=$(diff -rq -x manifest.txt "$snap" "$SAVES" 2>/dev/null | wc -l || true)
            if [ "$changes" -eq 0 ]; then
                echo "zx-save-safe: live $SAVES matches it"
            else
                echo "zx-save-safe: live $SAVES differs from it in $changes paths"
            fi
        fi
    else
        echo "zx-save-safe: latest none - no snapshot to compare against"
        echo "zx-save-safe: live $SAVES has $(files "$SAVES" 2>/dev/null) files"
    fi
    if ! n=$(running); then
        echo "zx-save-safe: the running-process check could not be made ($TASKLIST failed)"
    elif [ "${n:-0}" -gt 0 ]; then
        echo "zx-save-safe: ZX.exe is running ($n) - save and restore are refused right now"
    fi
    ;;
*)
    echo "usage: $0 save|restore [name|latest]|list|status" >&2
    exit 64
    ;;
esac
