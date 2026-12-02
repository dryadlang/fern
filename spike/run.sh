#!/usr/bin/env bash
# spike/run.sh - reproduce the Greeting spike: output check, AOT probes, timings.
#
#   DRYAD=/path/to/dryad spike/run.sh [check|probes|bench|builders|summary|all]
#
# DRYAD defaults to `dryad` on PATH. Use a Release build for `bench` and
# `builders`. Logs go to $OUT (default: spike/out, which is git-ignored).
#
# SPIKE, NOT LIBRARY CODE.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DRYAD="${DRYAD:-dryad}"
OUT="${OUT:-$HERE/out}"
REPS="${REPS:-5}"
BUNDLE="$OUT/greeting_bundle.dryad"

if ! command -v "$DRYAD" >/dev/null 2>&1; then
    echo "error: dryad binary not found: $DRYAD (set DRYAD=/path/to/dryad)" >&2
    exit 1
fi
mkdir -p "$OUT"

# The component and the driver in one file. Under `--vm` only functions
# defined in the script being run execute as bytecode, so this is the only
# shape in which the VM actually runs the component (see README.md).
make_bundle() {
    { cat "$HERE/greeting.dryad"; grep -v '"./greeting"' "$HERE/driver.dryad"; } > "$BUNDLE"
}

# config name -> command prefix and script
config_cmd() {
    case "$1" in
        interp-modules) echo "$DRYAD $HERE/driver.dryad" ;;
        vm-modules)     echo "$DRYAD --vm $HERE/driver.dryad" ;;
        interp-bundle)  echo "$DRYAD $BUNDLE" ;;
        vm-bundle)      echo "$DRYAD --vm $BUNDLE" ;;
    esac
}
CONFIGS="interp-modules vm-modules interp-bundle vm-bundle"

write_env() {
    {
        echo "date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
        echo "dryad: $("$DRYAD" --version 2>&1 | head -1)"
        echo "kernel: $(uname -sr)"
        echo "cpu: $(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2 | sed 's/^ //')"
        echo "cpus: $(nproc)"
        echo "load average at start: $(cut -d' ' -f1-3 /proc/loadavg)"
    } > "$OUT/env.txt"
}

run_check() {
    make_bundle
    local log="$OUT/check.log"
    : > "$log"
    echo "== identical output: interpreter and VM, N=100 per case ==" | tee -a "$log"
    for config in $CONFIGS; do
        # shellcheck disable=SC2046
        $(config_cmd "$config") 100 > "$OUT/stdout-$config.txt" 2> /dev/null
        echo "exit=$? sha256=$(sha256sum < "$OUT/stdout-$config.txt" | cut -d' ' -f1) $config" | tee -a "$log"
    done
    echo | tee -a "$log"
    echo "== stdout of interp-modules (the reference) ==" | tee -a "$log"
    cut -c1-240 "$OUT/stdout-interp-modules.txt" | tee -a "$log"
    echo | tee -a "$log"

    echo "== AOT: bytecode -> LLVM IR only (fails on any unsupported opcode, e.g. CALL_VALUE) ==" | tee -a "$log"
    "$DRYAD" compile "$BUNDLE" --aot --no-profile -o "$OUT/greeting_bundle.ll" 2>&1 \
        | sed "s#$OUT/##g" | tee -a "$log"
    echo "exit=${PIPESTATUS[0]}" | tee -a "$log"
    echo | tee -a "$log"

    echo "== AOT: analyze summary ==" | tee -a "$log"
    "$DRYAD" analyze "$BUNDLE" --no-profile 2>/dev/null | tail -4 | tee -a "$log"
    echo | tee -a "$log"

    echo "== AOT: native executable from the bundle ==" | tee -a "$log"
    rm -f "$OUT/greeting_bundle.aot"
    "$DRYAD" compile "$BUNDLE" --aot --link --executable --no-profile -o "$OUT/greeting_bundle.aot" 2>&1 \
        | grep -v 'override-module\|warning generated' | sed "s#$OUT/##g" | tee -a "$log"
    echo "compile exit=${PIPESTATUS[0]}" | tee -a "$log"
    if [[ -x "$OUT/greeting_bundle.aot" ]]; then
        "$OUT/greeting_bundle.aot" 100 > "$OUT/stdout-aot.txt" 2>/dev/null
        echo "run exit=$? sha256=$(sha256sum < "$OUT/stdout-aot.txt" | cut -d' ' -f1) aot" | tee -a "$log"
    else
        echo "no executable produced; nothing to run" | tee -a "$log"
    fi
    echo | tee -a "$log"

    # The executable above does not link because of the double quotes in the
    # string literals (aot-probes/06) and a float literal in the driver
    # (aot-probes/10). To see what AOT does with the component once it links:
    # the same greeting.dryad with \" replaced by ', and one call instead of
    # the driver. The markup differs from the real one only in its quotes.
    echo "== AOT: greeting.dryad with single-quoted attributes, one call ==" | tee -a "$log"
    local sq="$OUT/greeting_single_quoted.dryad"
    { sed "s/\\\\\"/'/g" "$HERE/greeting.dryad"; echo 'print(Greeting({ name: "World" }, null));'; } > "$sq"
    echo "interpreter: $("$DRYAD" "$sq" 2>&1)" | tee -a "$log"
    echo "vm:          $("$DRYAD" --vm "$sq" 2>&1)" | tee -a "$log"
    rm -f "$OUT/greeting_single_quoted.aot"
    "$DRYAD" compile "$sq" --aot --link --executable --no-profile -o "$OUT/greeting_single_quoted.aot" 2>&1 \
        | grep -v 'override-module\|warning generated' | sed "s#$OUT/##g" | tee -a "$log"
    if [[ -x "$OUT/greeting_single_quoted.aot" ]]; then
        echo "aot:         $("$OUT/greeting_single_quoted.aot" 2>&1) (exit=$?)" | tee -a "$log"
    else
        echo "aot:         no executable produced" | tee -a "$log"
    fi
}

run_probes() {
    local log="$OUT/probes.log"
    local tmp="$OUT/probes"
    mkdir -p "$tmp"
    : > "$log"
    for file in "$HERE"/aot-probes/*.dryad; do
        local name
        name="$(basename "$file" .dryad)"
        {
            echo "=== $name"
            echo "--- interpreter"
            "$DRYAD" "$file" 2>&1; echo "(exit=$?)"
            echo "--- vm"
            "$DRYAD" --vm "$file" 2>&1; echo "(exit=$?)"
            echo "--- aot compile (--executable)"
            rm -f "$tmp/$name.bin"
            "$DRYAD" compile "$file" --aot --link --executable --no-profile -o "$tmp/$name.bin" 2>&1 \
                | grep -v 'override-module\|warning generated' | sed "s#$OUT/##g"
            echo "--- aot run"
            if [[ -x "$tmp/$name.bin" ]]; then
                "$tmp/$name.bin" 2>&1; echo "(exit=$?)"
            else
                echo "(no executable produced)"
            fi
            echo
        } | tee -a "$log"
    done

    # The other AOT route: a companion .so next to the script, loaded by the
    # interpreter for @compile("AOT") functions. dlopen only finds it when the
    # script path contains a slash.
    {
        echo "=== 08_aot_decorator via companion .so"
        cp "$HERE/aot-probes/08_aot_decorator.dryad" "$tmp/"
        "$DRYAD" compile "$tmp/08_aot_decorator.dryad" --aot --link --no-profile \
            -o "$tmp/08_aot_decorator.so" 2>&1 | grep -v 'override-module\|warning generated' | sed "s#$OUT/##g"
        echo "--- dryad 08_aot_decorator.dryad (bare file name, run from its directory)"
        (cd "$tmp" && "$DRYAD" 08_aot_decorator.dryad 2>&1; echo "(exit=$?)")
        echo "--- dryad ./08_aot_decorator.dryad"
        (cd "$tmp" && "$DRYAD" ./08_aot_decorator.dryad 2>&1; echo "(exit=$?)")
    } | tee -a "$log"
}

# Which engine runs a function under --vm? DRYAD_VM_MAX_STEPS caps the number
# of bytecode instructions, so a 100000-iteration loop trips it only when the
# loop really executes on the bytecode VM.
run_vmprobe() {
    local log="$OUT/vm-probe.log"
    {
        echo "--- DRYAD_VM_MAX_STEPS=1000 dryad --vm vm-probe/local.dryad"
        DRYAD_VM_MAX_STEPS=1000 "$DRYAD" --vm "$HERE/vm-probe/local.dryad" 2>&1; echo "(exit=$?)"
        echo "--- DRYAD_VM_MAX_STEPS=1000 dryad --vm vm-probe/imported.dryad"
        DRYAD_VM_MAX_STEPS=1000 "$DRYAD" --vm "$HERE/vm-probe/imported.dryad" 2>&1; echo "(exit=$?)"
    } | tee "$log"
}

# One process per (config, case, N, rep). Appends to timings.tsv:
#   ns_per_call, total_us  - the driver's own clock around the loop of N calls
#   wall_ms, cpu_ms        - the whole process (start-up included), from bash
bench_one() {
    local config="$1" case_name="$2" n="$3" rep="$4"
    local times line ns us real user sys
    local TIMEFORMAT='%R %U %S'
    # shellcheck disable=SC2046
    times=$( { time $(config_cmd "$config") "$n" "$case_name" > /dev/null 2> "$OUT/.stderr"; } 2>&1 )
    line=$(grep '^timing ' "$OUT/.stderr")
    ns=$(sed -n 's/.* ns_per_call=\([0-9]*\).*/\1/p' <<< "$line")
    us=$(sed -n 's/.* total_us=\([0-9]*\).*/\1/p' <<< "$line")
    read -r real user sys <<< "${times//,/.}"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$config" "$case_name" "$n" "$rep" \
        "${ns:-FAILED}" "${us:-FAILED}" \
        "$(awk -v r="$real" 'BEGIN { printf "%d", r * 1000 }')" \
        "$(awk -v u="$user" -v s="$sys" 'BEGIN { printf "%d", (u + s) * 1000 }')" >> "$OUT/timings.tsv"
}

run_bench() {
    make_bundle
    write_env
    printf 'config\tcase\tn\trep\tns_per_call\ttotal_us\twall_ms\tcpu_ms\n' > "$OUT/timings.tsv"
    # Repetitions are the outer loop so that drift in machine load is spread
    # over every configuration instead of landing on one.
    for rep in $(seq 1 "$REPS"); do
        for config in $CONFIGS; do
            for case_name in plain hostile empty noop; do
                bench_one "$config" "$case_name" 10000 "$rep"
                bench_one "$config" "$case_name" 100000 "$rep"
            done
            bench_one "$config" long 1000 "$rep"
            bench_one "$config" long 10000 "$rep"
        done
        echo "bench: repetition $rep/$REPS done" >&2
    done
    echo "load average at end: $(cut -d' ' -f1-3 /proc/loadavg)" >> "$OUT/env.txt"
}

run_builders() {
    local log="$OUT/builders.log"
    : > "$log"
    for rep in 1 2 3; do
        echo "=== interpreter, run $rep" | tee -a "$log"
        "$DRYAD" "$HERE/builders.dryad" 20000 2>&1 | tee -a "$log"
        echo "=== vm, run $rep" | tee -a "$log"
        "$DRYAD" --vm "$HERE/builders.dryad" 20000 2>&1 | tee -a "$log"
    done
}

# Per (config, case, n): min, median and max of the driver's own figure, and
# the lowest whole-process CPU time divided by n. All in microseconds per call.
run_summary() {
    {
        printf 'config\tcase\tn\treps\tmin_us\tmedian_us\tmax_us\tmin_process_cpu_us\n'
        tail -n +2 "$OUT/timings.tsv" | grep -v FAILED | sort -t$'\t' -k1,1 -k2,2 -k3,3n -k5,5n | awk -F'\t' '
            function flush() {
                if (count == 0) { return }
                mid = int((count + 1) / 2)
                printf "%s\t%s\t%s\t%d\t%.2f\t%.2f\t%.2f\t%.2f\n", cfg, cs, n, count,
                    values[1] / 1000, values[mid] / 1000, values[count] / 1000, mincpu * 1000 / n
            }
            {
                key = $1 FS $2 FS $3
                if (key != last) { flush(); count = 0; last = key; cfg = $1; cs = $2; n = $3; mincpu = $8 }
                values[++count] = $5
                if ($8 < mincpu) { mincpu = $8 }
            }
            END { flush() }'
    } | tee "$OUT/summary.tsv"
    if grep -q FAILED "$OUT/timings.tsv"; then
        echo "warning: some runs FAILED, see $OUT/timings.tsv" >&2
    fi
}

case "${1:-all}" in
    check)    run_check ;;
    probes)   run_probes; run_vmprobe ;;
    bench)    run_bench; run_summary ;;
    builders) run_builders ;;
    summary)  run_summary ;;
    all)      run_check; run_probes; run_vmprobe; run_builders; run_bench; run_summary ;;
    *) echo "usage: $0 [check|probes|bench|builders|summary|all]" >&2; exit 2 ;;
esac
