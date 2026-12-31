#!/usr/bin/env bash
# coverage/run.sh - what each Dryad engine does with the things Fern needs.
#
#   DRYAD=/path/to/dryad coverage/run.sh            print the table
#   DRYAD=/path/to/dryad coverage/run.sh --write    put it in README.md
#
# DRYAD defaults to `dryad` on PATH. DRYAD_REV, if set, is printed next to the
# version: a release and a build of main both call themselves "dryad 2.0.0".
#
# Every file in probes/ is one row of the table. Its header names the row and
# says what the program must print:
#
#   // title: Reading a prop
#   // group: Rendering a component
#   // expect: World
#   // bytecode: 1
#   // flags: --allow-net          (optional, passed to dryad)
#
# A probe is run on the three engines:
#
#   interpreter   dryad probe.dryad
#   bytecode VM   dryad --vm probe.dryad
#   AOT           dryad compile probe.dryad --aot --link --executable,
#                 then the executable
#
# `--vm` hands some code to the interpreter without saying so, and prints the
# same answer either way. The `bytecode: N` line is how a probe tells the two
# apart. N is a number of VM steps that the part being measured goes over and
# the rest of the file does not. The probe is run once more with
# DRYAD_VM_MAX_STEPS=N: if that run stops at the step limit the code ran as
# bytecode, and if it finishes the interpreter ran it. A file with nothing but
# top-level statements uses 1.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
README="$ROOT/README.md"
DRYAD="${DRYAD:-dryad}"
START='<!-- coverage:start -->'
END='<!-- coverage:end -->'

YES="🟩"
HALF="🟨"
NO="🟥"

mode="${1:-print}"
if [[ "$mode" != "print" && "$mode" != "--write" ]]; then
    echo "usage: coverage/run.sh [--write]" >&2
    exit 2
fi
if ! command -v "$DRYAD" >/dev/null 2>&1; then
    echo "error: dryad binary not found: $DRYAD (set DRYAD=/path/to/dryad)" >&2
    exit 1
fi
# Dryad links AOT executables with clang. Without it every AOT cell would say
# "does not build" for a reason that has nothing to do with Dryad.
if ! command -v clang >/dev/null 2>&1; then
    echo "error: clang not found; the AOT column cannot be measured" >&2
    exit 1
fi
DRYAD="$(command -v "$DRYAD")"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

header() {
    sed -n "s|^// $2: ||p" "$1" | head -1
}

# A few words on a run that did not print the expected line.
why() {
    local status="$1" out="$2" first
    first="$(printf '%s\n' "$out" | head -1 | tr -d '`|' | cut -c1-24)"
    if [[ "$status" == 124 ]]; then
        echo "does not finish"
    elif [[ "$out" == *"Parser error"* ]]; then
        echo "does not parse"
    elif [[ "$out" == Error:* ]]; then
        echo "stops with an error"
    elif [[ -z "$first" ]]; then
        echo "prints nothing"
    else
        echo "prints \`$first\`"
    fi
}

rows="$tmp/rows.md"
: > "$rows"
total=0
interp_yes=0
vm_yes=0
aot_yes=0
last_group=""

cd "$HERE/probes" || exit 1
for file in [0-9]*.dryad; do
    title="$(header "$file" title)"
    group="$(header "$file" group)"
    expect="$(header "$file" expect)"
    budget="$(header "$file" bytecode)"
    flags="$(header "$file" flags)"
    if [[ -z "$title" || -z "$group" || -z "$expect" || -z "$budget" ]]; then
        echo "error: $file needs title, group, expect and bytecode lines" >&2
        exit 1
    fi
    echo "probe: $file" >&2
    total=$((total + 1))

    # shellcheck disable=SC2086
    out="$(timeout 60 "$DRYAD" $flags "$file" 2>&1)"
    status=$?
    if [[ "$out" == "$expect" ]]; then
        interp="$YES"
        interp_yes=$((interp_yes + 1))
    else
        interp="$NO $(why "$status" "$out")"
    fi

    # shellcheck disable=SC2086
    out="$(timeout 60 "$DRYAD" $flags --vm "$file" 2>&1)"
    status=$?
    if [[ "$out" != "$expect" ]]; then
        vm="$NO $(why "$status" "$out")"
    else
        # shellcheck disable=SC2086
        out="$(DRYAD_VM_MAX_STEPS="$budget" timeout 60 "$DRYAD" $flags --vm "$file" 2>&1)"
        status=$?
        if [[ "$out" == *"VM step limit exceeded"* ]]; then
            vm="$YES"
            vm_yes=$((vm_yes + 1))
        elif [[ "$out" == "$expect" ]]; then
            vm="$HALF interpreter runs it"
        else
            vm="$NO $(why "$status" "$out")"
        fi
    fi

    bin="$tmp/${file%.dryad}"
    out="$(timeout 300 "$DRYAD" compile "$file" --aot --link --executable --no-profile -o "$bin" 2>&1)"
    if [[ ! -x "$bin" ]]; then
        if [[ "$out" == *"Parser error"* ]]; then
            aot="$NO does not parse"
        else
            aot="$NO does not build"
        fi
    else
        out="$(timeout 60 "$bin" 2>&1)"
        status=$?
        if [[ "$out" == "$expect" ]]; then
            aot="$YES"
            aot_yes=$((aot_yes + 1))
        else
            aot="$NO $(why "$status" "$out")"
        fi
    fi

    if [[ "$group" != "$last_group" ]]; then
        echo "| **$group** | | | |" >> "$rows"
        last_group="$group"
    fi
    echo "| [$title](coverage/probes/$file) | $interp | $vm | $aot |" >> "$rows"
done

version="$("$DRYAD" --version 2>&1 | head -1)"
if [[ -n "${DRYAD_REV:-}" ]]; then
    version="$version ($DRYAD_REV)"
fi

block="$tmp/block.md"
{
    echo "Of $total probes, the interpreter runs $interp_yes, the bytecode VM $vm_yes and AOT $aot_yes."
    echo "Measured on $(date -u +%Y-%m-%d) with $version."
    echo
    echo "| | Interpreter | Bytecode VM | AOT |"
    echo "|:--|:--|:--|:--|"
    cat "$rows"
    echo
    echo "- $YES runs on that engine and prints the right answer."
    echo "- $HALF prints the right answer under \`--vm\`, but the interpreter is what ran it."
    echo "- $NO does not run, or prints something else."
} > "$block"

if [[ "$mode" == "print" ]]; then
    cat "$block"
    exit 0
fi

if ! grep -qxF "$START" "$README" || ! grep -qxF "$END" "$README"; then
    echo "error: $README has no '$START' ... '$END' lines to write between" >&2
    exit 1
fi
awk -v start="$START" -v end="$END" -v block="$block" '
    $0 == start {
        print
        while ((getline line < block) > 0) print line
        skipping = 1
        next
    }
    $0 == end { skipping = 0 }
    !skipping { print }
' "$README" > "$tmp/README.md" && cat "$tmp/README.md" > "$README"
echo "wrote $README" >&2
