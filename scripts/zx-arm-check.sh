#!/usr/bin/env bash
# Gate before every test run: the launcher, the binary, the switches, the saves.
#
# Written after four preventable test runs were spent on mistakes that this
# script would have caught: a launch line left in after an edit (two launches in
# one file), a switch the sweep stripped because it was not in KEPT, a "armed"
# claim that was never written to the file, a candidate binary that kept
# running after a run was reported as finished, and a save tree flattened by a
# restore. Exit code 0 only when every check passes.
#
# This is the larpcity tree (`main`): the launchers run `larp.exe run ...` and
# the picture comes from LARP_* ENVIRONMENT variables. larp has NO KEPT list and
# never clears switches - apps/larp/src/run.rs reads each variable where it is
# used - so the Darner gate's "every switch set is in KEPT" check has no
# meaning here and is gone. What replaces it is the opposite risk: a name the
# launcher sets but nothing reads (a typo, or a Darner name carried over) would
# silently pin nothing, so each LARP_* name is now checked to be read by a call
# in the tree (env::var, env: Some, switch::on("NAME"), ...) - naming a switch
# in a comment is not a reader.
set -uo pipefail

GAME=${GAME:-/mnt/d/Installed_Games/GTA6/GTA6.Xbox.v1.0.2.1-CYBERLEEK}
REPO=${REPO:-/mnt/d/Projects/ZeeX}
LAUNCHER=${LAUNCHER:-"$GAME/ZZZ - play.cmd"}
# The engine lives in <game>\zx\, NOT beside the title. The game ships
# msvcp140.dll 14.29 and Windows resolves a DLL from the exe's own folder first,
# so an engine in the game root loads 14.29 and dies in MSVCP140.dll+0x12f70
# (0xc0000005) on the first frames; from zx\ it gets System32's 14.51 (the
# runtime the eval ran on). The cwd is still the game folder - the title path is
# passed and data.rpf is found from it.
ENGINE=${ENGINE:-$GAME/zx/ZX.exe}
# The golden save tree stays where it was captured (under victory); the larp
# build keeps its live data (saves, settings, logs) under %LOCALAPPDATA%\larp,
# which LARP_DATA_DIR defaults to. The launchers set no home variable.
VICTORY=${VICTORY_DIR:-/mnt/c/Users/ZorionTen/AppData/Local/victory}
LARP_HOME=${LARP_HOME_DIR:-/mnt/c/Users/ZorionTen/AppData/Local/larp}
RUN_RS="$REPO/apps/larp/src/run.rs"
TASKLIST=/mnt/c/Windows/System32/tasklist.exe
fail=0
bad() { printf '  FAIL %s\n' "$*"; fail=$((fail + 1)); }
ok() { printf '  ok   %s\n' "$*"; }

# `zx-arm-check.sh stamp` writes the stamp the gate looks for; the hash is
# computed in exactly one place, so a manual `sha256sum` cannot disagree with it.
# It hashes the launcher and the larp tree's runner (run.rs: where the switches
# are read and the console, streams and graphics residency are decided), not
# Darner's play.rs, which this tree does not have.
STAMP=${STAMP:-/tmp/opencode/zx/review-stamp}
stamp_hash() { { sha256sum "$LAUNCHER"; sha256sum "$RUN_RS"; } | sha256sum | cut -d" " -f1; }
if [ "${1:-}" = "stamp" ]; then
    mkdir -p "$(dirname "$STAMP")"; stamp_hash >"$STAMP"; cp "$LAUNCHER" "$STAMP.plain"
    sha256sum "$RUN_RS" | cut -d' ' -f1 >"$STAMP.run"
    echo "stamped $(cat "$STAMP")"; exit 0
fi

echo "== launcher: $LAUNCHER"
[ -f "$LAUNCHER" ] || { echo "  FAIL missing"; exit 1; }

# 1. Exactly one launch line, and it names a binary that exists.
# A launch line starts with an image name - bare (`ZX.exe run ...`) or quoted
# with its folder (`"%~dp0zx\ZX.exe" run ...`, the form the launchers use since
# the engine moved into zx\) - and that binary is <game>\zx\ZX.exe.
# `taskkill /IM ZX.exe` names one too but is a command with a leading switch, so
# the patterns are anchored to the leading token.
mapfile -t launches < <(grep -nE '^("([^"]*\.exe)"|[A-Za-z][A-Za-z0-9._-]*\.exe)( .*)?$' "$LAUNCHER")
if [ "${#launches[@]}" -eq 1 ]; then
    ok "one launch line: ${launches[0]#*:}"
else
    bad "${#launches[@]} launch lines (a leftover one runs a second build afterwards):"
    printf '       %s\n' "${launches[@]}"
fi
# The image the line starts with, as a path under the game folder: strip the
# leading token, its quotes, the launcher's `%~dp0`, and the backslashes cmd
# path uses.
exe=${launches[0]:-}
exe=${exe#*:}; exe=${exe%% *}; exe=${exe%\"}; exe=${exe#\"}
exe=${exe#"%~dp0"}; exe=${exe//\\//}
case "$exe" in /*) ;; *) exe="$GAME/$exe";; esac
if [ -n "$exe" ] && [ -f "$exe" ] && [ "$exe" = "$ENGINE" ]; then
    ok "binary ${exe#"$GAME"/}: $(stat -c%s "$exe") bytes, $(stat -c%y "$exe" | cut -c1-16)"
elif [ -n "$exe" ] && [ -f "$exe" ]; then
    bad "the launch line runs ${exe#"$GAME"/}, not the engine the gate checks (${ENGINE#"$GAME"/})"
else
    bad "binary '${exe:-none}' is not in the game folder"
fi
# Provenance: a binary older than the newest source file is a stale build, and
# a stale build is indistinguishable from a fresh one by size alone (this caught
# a run where "deployed" printed and the copy had silently failed).
# Examples, tests and benches do not go into the binary: an edit there must not
# force a rebuild.
newest_src=$(find "$REPO/apps" "$REPO/crates" -name '*.rs' \
    -not -path '*/examples/*' -not -path '*/tests/*' -not -path '*/benches/*' \
    -newer "$ENGINE" -print -quit 2>/dev/null)
if [ -z "$newest_src" ]; then
    ok "binary is newer than every source file"
else
    bad "binary is older than ${newest_src#"$REPO"/} - rebuild (the run would test old code)"
fi

diag=no
case "$exe" in *diag*) diag=yes;; esac
ok "build: $([ "$diag" = yes ] && echo 'diagnostics (slower: only splits matter)' || echo 'release (numbers comparable)')"

# 2. Every switch appears once, and every LARP_ name is read somewhere.
#    A launcher pins a switch with `set "LARP_X=v"` in the environment; this is
#    the correct route for larp because nothing clears the environment (no
#    sweep, no KEPT). larp has no --set route at all: what a run sees is exactly
#    what the set block names.
pinned_names() {
    { grep -oE '^set "?(LARP_[A-Z0-9_]+)=' "$1" | sed -E 's/^set "?//; s/=$//'
    } | sort
}
# NAME=VALUE, so two launchers can be compared by what they set. cmd strips one
# pair of quotes around a `set` argument and the value may contain spaces (a
# path with one), so the quotes and the assignment are stripped here.
pinned_values() {
    { grep -oE '^set "(LARP_[A-Z0-9_]+=[^"]*)"' "$1" | sed -E 's/^set "//; s/"$//'
      grep -oE '^set LARP_[A-Z0-9_]+=[^ ]*' "$1" | sed -E 's/^set //'
    } | sort
}
# A name being read is a call, not a mention. What counts:
#   env::var("NAME"), env::var_os("NAME"), env: Some("NAME"),
#   var("NAME") / var_is("NAME"), switch::on("NAME") / switch::word_in("NAME"),
#   and the tree's small readers that take the name they read: env_* helpers
#   (env_path, env_on, env_f32, env_flag, ...), mb("NAME", default),
#   named("NAME"), value_on("NAME", ...).
# On a line that is not a comment: a doc comment naming the switch
# ("`LARP_X` asks ...") is exactly what let a carried-over Darner name pass the
# old presence check, so it does not count. Neither does a setter
# (set_var, Command::env) - that writes, it does not read.
#
# The one indirect shape in this tree is run.rs's console switch: the name is
# an element of a string list and the file reads whatever it holds
# (`env::var_os(name)`). A quoted element in a file that reads a variable by
# name counts as that name's read.
#
# A new reader helper that takes a name must be added to the call list below,
# or the names it reads are reported unread (a false alarm, never a pass).
read_somewhere() {
    local name=$1 f hits
    local direct="(env::var(_os)?|env_[a-z0-9_]+|var|var_is|value_on|mb|named|switch::(on|word_in)|word_in)\(\"$name\"[[:space:],)]|(env: *Some)\(\"$name\"[[:space:],)]"
    # Captured, not piped into grep -q: an early exit there is a SIGPIPE for the
    # searcher, and pipefail would turn a found read into a failure.
    hits=$(grep -rnE --include='*.rs' "$direct" "$REPO/apps" "$REPO/crates" 2>/dev/null |
        grep -vE '^[^:]+:[0-9]+:[[:space:]]*//')
    [ -n "$hits" ] && return 0
    while IFS= read -r f; do
        grep -qE '(^|[^[:alnum:]_])var(_os)?\(name\)' "$f" || continue
        hits=$({ grep -nF "[\"$name\"" "$f"; grep -nF ", \"$name\"" "$f"; } |
            grep -vE '^[0-9]+:[[:space:]]*//')
        [ -n "$hits" ] && return 0
    done < <(grep -rlF --include='*.rs' "\"$name\"" "$REPO/apps" "$REPO/crates" 2>/dev/null)
    return 1
}
dups=$(pinned_names "$LAUNCHER" | uniq -d)
[ -z "$dups" ] && ok "no switch pinned twice" || bad "pinned twice: $dups"
unread=()
while read -r name; do
    read_somewhere "$name" || unread+=("$name")
done < <(pinned_names "$LAUNCHER")
if [ "${#unread[@]}" -eq 0 ]; then
    ok "every switch set is read in apps/ or crates/"
else
    bad "no reader in apps/ or crates/ (a typo, or a Darner name left over; a reader is a call such as env::var(\"NAME\"), env: Some(\"NAME\") or switch::on(\"NAME\"), not a mention in a comment): ${unread[*]}"
fi

# 3. No build of ours left running - a leftover keeps the game up while a run
#    is reported finished.
running=$("$TASKLIST" /FO CSV 2>/dev/null | grep -icE '"(ZX|ZX-[a-z0-9-]+)\.exe"')
[ "$running" -eq 0 ] && ok "nothing of ours is running" || bad "$running ZX* process(es) still running"

# 4. The saves are the frozen tree, so the run starts at the same spot.
if [ -d "$VICTORY/save-golden" ]; then
    g=$(find "$VICTORY/save-golden" -type f | wc -l)
    l=$(find "$LARP_HOME/data" -path '*/saves/*' -type f 2>/dev/null | wc -l)
    ok "golden saves: $g files (live: $l, mirrored at launch)"
    find "$VICTORY/save-golden" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*' | grep -q . ||
        bad "golden has no slot directory: capture would restore a flattened tree"
else
    bad "no golden saves: every run starts wherever the last one ended"
fi

# 4b. Every other launcher must carry the same configuration as the armed one,
#     or a "normal play" cmd silently drifts from the measured one (the only
#     difference allowed is what the file names say: the save mirror). Both
#     launchers use the `set` route now, so the values are compared directly.
NORMAL="$GAME/PLAY - keep saves.cmd"
if [ -f "$NORMAL" ]; then
    a=$(pinned_values "$LAUNCHER")
    b=$(pinned_values "$NORMAL")
    if [ "$a" = "$b" ]; then
        ok "PLAY - keep saves.cmd carries the same switches"
    else
        bad "PLAY - keep saves.cmd differs from the armed launcher: $(diff <(printf '%s\n' "$a") <(printf '%s\n' "$b") | head -3 | tr '\n' ' ')"
    fi
fi

# 4c. The picture a code-A/B run is measured under. larp takes it from LARP_*
#     environment variables (no settings file decides it, unlike Darner's
#     menu keys), so this compares the launcher's own `set` lines with
#     scripts/zx-bench-picture.txt, one LARP_* line per rule:
#       NAME=VALUE   the launcher must set NAME to VALUE
#       !NAME        the launcher must not set NAME
PICTURE="$REPO/scripts/zx-bench-picture.txt"
if [ ! -f "$PICTURE" ]; then
    bad "no $PICTURE: the measurement's picture settings are stated nowhere"
else
    declare -A launcher_value=()
    while IFS= read -r kv; do
        [ -n "$kv" ] && launcher_value[${kv%%=*}]=${kv#*=}
    done < <(pinned_values "$LAUNCHER")
    mismatch=0
    while IFS= read -r rule || [ -n "$rule" ]; do
        rule=${rule%$'\r'}
        case "$rule" in ''|'#'*) continue;; esac
        rule=${rule%"${rule##*[![:space:]]}"}
        case "$rule" in
        '!'*)
            key=${rule#!}
            if [ -n "${launcher_value[$key]+set}" ]; then
                bad "the launcher sets $key (a measurement must not run under it)"
                mismatch=$((mismatch + 1))
            fi
            ;;
        *=*)
            key=${rule%%=*}; want=${rule#*=}
            if [ -z "${launcher_value[$key]+set}" ]; then
                bad "$key is $want but the launcher does not set it"
                mismatch=$((mismatch + 1))
            elif [ "${launcher_value[$key]}" != "$want" ]; then
                bad "$key is $want but the launcher sets ${launcher_value[$key]}"
                mismatch=$((mismatch + 1))
            fi
            ;;
        *)
            bad "rule '$rule' is neither NAME=VALUE nor !NAME (fix scripts/zx-bench-picture.txt)"
            mismatch=$((mismatch + 1))
            ;;
        esac
    done <"$PICTURE"
    [ "$mismatch" -eq 0 ] && ok "measurement picture settings match scripts/zx-bench-picture.txt"
fi

# 4d. No third-party graphics proxy installed as files. The upscaler worth ~4.7 %
#     frame time (45.1 / 44.7 ms against a 47.1 ms control) at the same picture
#     sets no LARP_* variable at all: it is dxgi.dll, dlssg_sm86.ini, the
#     dlssg_sm86\ folder and the launcher's .zeex-upscaler.json receipt in zx\,
#     so 4c cannot see it. A lap with those installed is a different measurement,
#     not a faster engine, and must be declared as such instead of passing as a
#     normal one:
#       ZX_MEASURE_ACCELERATOR=1   this run IS the accelerated measurement
accel=()
for f in 'zx\dxgi.dll' 'zx\dlssg_sm86.ini' 'zx\dlssg_sm86' 'zx\.zeex-upscaler.json'; do
    [ -e "$GAME/${f//\\//}" ] && accel+=("$f")
done
if [ "${#accel[@]}" -eq 0 ]; then
    ok "no accelerator files in zx\\ (the measurement is the engine alone)"
elif [ "${ZX_MEASURE_ACCELERATOR:-0}" = 1 ]; then
    ok "accelerator files present, and this run is declared the accelerated measurement"
    printf '  note %s\n' "${accel[*]}"
else
    bad "accelerator files installed in zx\\ (${accel[*]}): the run would be the accelerated measurement (~4.7 % faster at the same picture), not the engine alone - remove them, or declare it with ZX_MEASURE_ACCELERATOR=1"
fi

# 5. A reviewer pass over the exact launcher that is armed. The stamp is the
#    launcher's hash plus run.rs's, written only after a review; any edit
#    invalidates it, so "I armed it without a pass" cannot happen silently.
hash=$(stamp_hash)
# A bisect step changes only the mask of LARP_SHADER_OPT; the review covered the
# procedure, so that one value is allowed to differ from the stamped text.
mask_only() {
    [ -f "$STAMP.plain" ] && [ -f "$STAMP.run" ] || return 1
    # The mask allowance covers the launcher text only: run.rs must still be the
    # one reviewed, or the stamp would survive a change to how a switch is read.
    [ "$(cat "$STAMP.run")" = "$(sha256sum "$RUN_RS" | cut -d' ' -f1)" ] || return 1
    local a b
    a=$(sed -E 's/LARP_SHADER_OPT=[0-9]+/LARP_SHADER_OPT=N/g' "$STAMP.plain")
    b=$(sed -E 's/LARP_SHADER_OPT=[0-9]+/LARP_SHADER_OPT=N/g' "$LAUNCHER")
    [ "$a" = "$b" ]
}
if [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$hash" ]; then
    ok "reviewed configuration (stamp matches this launcher)"
elif mask_only; then
    ok "reviewed configuration, only the bisect mask changed since the review"
else
    bad "no reviewer pass for this launcher - run the reviewer, then: $0 stamp"
fi

echo
[ "$fail" -eq 0 ] && echo "ARMED: all checks passed" || echo "NOT ARMED: $fail check(s) failed"
exit $((fail > 0))
