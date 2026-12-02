# Spike results: `Greeting` on the three Dryad engines

These are the results of one run, on one machine, on 2026-12-02. They are not
a portability claim.

- Dryad 2.0.0, `dryadlang/source` `main` at `cfb8ed6`, Release build (`-O3`).
- Linux 7.3 on an Intel Core i5-1135G7, 8 logical CPUs.
- The machine was a desktop in use, with an unrelated compile job running:
  the load average was 12.6 when the timing run started and 17.9 when it
  ended. Timings are noisy. Each figure has five repetitions; the minimum is
  the best estimate of the cost, the median and maximum show the noise.
- Raw logs are in [`raw/`](raw/). How to reproduce: [README.md](README.md).

## Summary

| Question | Answer |
|----------|--------|
| Same output on all three engines? | **No.** The interpreter and the bytecode VM produce byte-identical output. AOT does not run the component. |
| Cost of one `Greeting` render, interpreter | 12.6 to 13.5 µs (minimum), 16.6 to 16.9 µs (median) |
| Cost of one `Greeting` render, bytecode VM | 8.7 µs (minimum), 12.1 µs (median) |
| Cost of one `Greeting` render, AOT | **Not measured: no working executable.** |
| Where the time goes | Escaping. About 0.6 to 1.0 µs per byte of interpolated text, against about 3 to 5 µs for the rest of the render. |

Two results were not expected and change what the compiler can emit:

1. **AOT cannot run string-building code at all today.** It compiles the
   component without complaint in most cases and the executable then prints
   `0`, `null` or nothing. Details below.
2. **`--vm` only runs the main script's functions as bytecode.** A component
   imported from another module runs on the interpreter even with `--vm`.

## Identical output

`driver.dryad` prints, for each case, the markup and the number of calls and
bytes. Its stdout was compared in four configurations (see README.md for what
each one is):

```
exit=0 sha256=272b709c...d6b4445b interp-modules
exit=0 sha256=272b709c...d6b4445b vm-modules
exit=0 sha256=272b709c...d6b4445b interp-bundle
exit=0 sha256=272b709c...d6b4445b vm-bundle
```

The markup itself:

```
case=plain markup=<section class="card"><h1>Hello, World</h1><button data-fern-on="click:UNSIGNED-SPIKE-PLACEHOLDER.Greeting.wave">Wave</button></section>
case=hostile markup=<section class="card"><h1>Hello, &lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt; &amp; &#39;co&#39;</h1><button data-fern-on="click:UNSIGNED-SPIKE-PLACEHOLDER.Greeting.wave">Wave</button></section>
```

AOT (`dryad compile greeting_bundle.dryad --aot --link --executable`) does not
produce an executable:

```
greeting_bundle.aot.ll:33:65: error: constant expression type mismatch: got type '[16 x i8]' but expected '[34 x i8]'
   33 | @dryad_lit_Greeting_0 = private unnamed_addr constant [34 x i8] c"<section class=\"card\"><h1>Hello, \00"
Error: clang linking failed with exit code 1
```

The double quote in the string literal is the cause. With every `\"` in
`greeting.dryad` replaced by `'` so that it links, and a single call instead
of the driver:

```
interpreter: <section class='card'><h1>Hello, World</h1><button data-fern-on='click:UNSIGNED-SPIKE-PLACEHOLDER.Greeting.wave'>Wave</button></section>
vm:          <section class='card'><h1>Hello, World</h1><button data-fern-on='click:UNSIGNED-SPIKE-PLACEHOLDER.Greeting.wave'>Wave</button></section>
aot:         null (exit=0)
```

So the answer for AOT is not "slower" or "different in a detail": the
component does not render.

## AOT: what broke

Each probe in `aot-probes/` isolates one construct. All of them give the same
output on the interpreter and the VM.

| Probe | Construct | Interpreter and VM | AOT executable |
|-------|-----------|--------------------|----------------|
| 01 | String literal without `"`, integer arithmetic | `<h1>Hello</h1>`, `42` | Same. This works. |
| 02 | `string + string` | `Hello, World` | Compiles. Prints `0`. |
| 03 | Call by name to a function in the same file | three lines | Compiles. Prints nothing. |
| 04 | An intrinsic (`__string_length`) | `3` | Compiles. Prints `null`. |
| 05 | Object literal and property read | `World` | Compiles. Prints `0`. |
| 06 | String literal containing `"` | the string | Does not link (LLVM IR error). |
| 07 | `Greeting` reduced to literals and `+` only | the markup | Compiles. Prints `0`. |
| 08 | `@compile("AOT")` function that concatenates | `Hello, World` | Executable prints `null`. Through the companion `.so`, the call returns `0`. |
| 09 | Call through a function value | `from Target` | Compile error: `micro_ir: unsupported opcode CALL_VALUE`. |
| 10 | Float literal with an integral value (`1000000.0`) | `2.5e+06` | Does not link (LLVM IR error). |
| 11 | A function named `main` | `from main` | Does not link (`invalid redefinition of function 'main'`). |

Probes 02 to 05 are the serious ones: the compile succeeds, the program exits
with status 0, and the output is wrong. Nothing reports a problem.

`run.sh` compiles the probes with `--no-profile`. I also ran 02, 03, 04, 05
and 07 by hand with the default profiling pass, and 02 with `: string`
annotations on every variable. The output was the same each time. Those
runs are not in `raw/`.

The causes, from reading the Dryad source at the commit above (I did not
change or debug Dryad, so treat these as a reading, not a diagnosis):

- **02.** `llvm_backend.cpp` lowers a generic `+` by unboxing both operands as
  32-bit integers first; a string unboxes to 0. `dryad_variant_add` in
  `aot_runtime.c` has no string case either.
- **03, 04.** `micro_ir.cpp` lowers `CALL` and every intrinsic to
  `dryad_intrinsic_slow`, which in `aot_runtime.c` ignores its arguments and
  returns null. The top-level statement `Outer();` is itself such a call,
  which is why probe 03 prints nothing at all.
- **05.** A property read is lowered to `dryad_instance_get_field` and the
  result is unboxed as an integer.
- **06, 10.** The LLVM IR writer emits `\"` for a quote and `1e+06` or `100`
  for a float constant. LLVM IR accepts neither.

Three more things about AOT that matter to Fern:

- `dryad analyze` reports "Fast Path ratio: 42.8%" for the bundle and lists
  210 slow-path sites, the four `+` in `Greeting` among them. Its advice is
  to add type annotations. It does not say that in an executable a slow-path
  site gives `0` or null instead of a slower correct result.
- Dryad's own triple gate (`docs/examples/run_benchmark.sh --triple`) counts
  an example as passing AOT when `dryad compile --aot` exits 0. It does not
  run the result. Passing that gate says nothing about identical behaviour.
- The companion `.so` is only loaded when the script path contains a slash.
  `dryad 08_aot_decorator.dryad` silently falls back to bytecode and prints
  `Hello, World`; `dryad ./08_aot_decorator.dryad` loads the `.so` and prints
  `0`. The same program gives two answers depending on how its path is typed.

No workaround was applied to the component. The only construct that worked is
printing a literal, and a render is concatenation, so there is nothing to
work around with: the design was left as the architecture document describes
it and the failure is reported here instead.

## Render cost per call

Microseconds per call of `Greeting({ name: ... }, null)`, as minimum / median /
maximum of five runs. Each run is its own process and times a loop of N calls.

| Case | N | Interpreter, modules | Interpreter, bundle | VM, bundle | `--vm`, modules |
|------|---|----------------------|---------------------|------------|-----------------|
| `plain` | 100000 | 13.5 / 16.6 / 43.6 | 12.6 / 16.9 / 38.6 | 8.7 / 12.1 / 14.1 | 12.3 / 15.5 / 32.1 |
| `plain` | 10000 | 12.8 / 16.0 / 47.5 | 13.7 / 15.6 / 47.2 | 9.1 / 13.6 / 16.7 | 10.9 / 13.0 / 33.5 |
| `hostile` | 100000 | 82.2 / 113.1 / 229.5 | 72.3 / 90.9 / 178.8 | 62.7 / 68.5 / 91.6 | 88.5 / 98.3 / 208.1 |
| `hostile` | 10000 | 73.9 / 97.7 / 210.6 | 64.7 / 98.5 / 210.1 | 47.4 / 54.9 / 80.8 | 79.4 / 88.1 / 210.4 |
| `long` | 10000 | 904.4 / 1266.4 / 2665.2 | 999.7 / 1066.2 / 1853.3 | 652.8 / 917.5 / 2168.9 | 1000.5 / 1234.2 / 3140.8 |
| `long` | 1000 | 1033.5 / 1311.1 / 2748.5 | 887.8 / 1055.8 / 2445.3 | 701.6 / 1173.0 / 1962.0 | 938.7 / 1117.0 / 2810.2 |
| `empty` | 100000 | 6.6 / 7.7 / 14.5 | 4.7 / 8.0 / 15.3 | 6.8 / 8.1 / 14.3 | 6.1 / 9.4 / 14.8 |
| `empty` | 10000 | 7.1 / 11.3 / 15.5 | 4.7 / 8.0 / 22.0 | 6.7 / 11.2 / 19.1 | 5.5 / 12.8 / 19.3 |
| `noop` | 100000 | 1.8 / 1.9 / 4.2 | 1.4 / 2.3 / 4.0 | 1.4 / 2.3 / 3.4 | 1.3 / 1.5 / 2.7 |
| `noop` | 10000 | 1.9 / 2.1 / 8.1 | 1.3 / 2.5 / 4.5 | 1.5 / 2.2 / 4.6 | 1.2 / 1.7 / 4.8 |
| any | any | AOT: not measured, no working executable | | | |

The cases:

- `plain`: `name = "World"`. Nothing to escape. The headline figure.
- `hostile`: `name = <script>alert("x")</script> & 'co'`, 35 bytes of which 12
  are escaped.
- `long`: `name` is 1024 bytes with nothing to escape.
- `empty`: `name = ""`. The escape function returns at once, so this is the
  render without any escaping work.
- `noop`: the same loop, props object and call, with a function that returns
  `""`. This is the part of every figure that is not rendering.

Cross-check. The CPU time of the whole process (user plus system, start-up
included) divided by N, lowest of five, at the larger N:

| Case | N | Interpreter, modules | Interpreter, bundle | VM, bundle | `--vm`, modules |
|------|---|----------------------|---------------------|------------|-----------------|
| `plain` | 100000 | 13.63 | 12.71 | 8.83 | 12.40 |
| `hostile` | 100000 | 82.03 | 71.73 | 61.78 | 87.63 |
| `long` | 10000 | 903.60 | 993.20 | 647.30 | 995.20 |
| `empty` | 100000 | 6.71 | 4.84 | 7.01 | 6.23 |
| `noop` | 100000 | 1.97 | 1.49 | 1.56 | 1.44 |

It agrees with the minimum of the in-process clock to within a few percent,
so the minimums are not an artefact of the clock. The spread between minimum
and maximum is the other load on the machine.

### What the figures are made of

Derived from the minimums above, so approximate:

| | Interpreter (bundle) | VM (bundle) |
|---|---|---|
| Loop, props object and call (`noop`) | 1.4 µs | 1.4 µs |
| Render with no escaping work (`empty` − `noop`) | 3.4 µs | 5.5 µs |
| Escaping, per byte of text (`long` − `empty`, over 1024 bytes) | 0.97 µs | 0.63 µs |
| Escaping 35 bytes with 12 replacements (`hostile` − `empty`) | 68 µs | 56 µs |
| The same per-byte cost for 10 KB of interpolated text | about 10 ms | about 6.5 ms |

- The static part of the render is cheap. Five appends, a property read and
  two calls cost a few microseconds.
- Escaping costs about a microsecond per byte even when there is nothing to
  escape. Dryad cannot read a byte of a string directly, so the function
  copies the string into a scratch buffer and runs an interpreted loop over
  it: an intrinsic call, a comparison, an increment and a loop test per byte.
  There is nothing left to remove from that loop in Dryad.
- When there is something to escape it costs several microseconds per
  replaced character, because each one builds two new strings.
- The VM is faster where there is a loop to run (`plain`, `hostile`, `long`)
  and not where there are only calls (`empty`). Reading the source, each call
  into a bytecode function sets up a new VM instance; I did not measure that
  separately.

## String building

The architecture document says a template "appends to one string builder".
`builders.dryad` builds the same 136-byte `Greeting` markup six ways.
Microseconds per build, lowest of three runs of 20000 builds:

| Candidate | Interpreter | `--vm` |
|-----------|-------------|--------|
| A. One string, one `+` per append | 3.0 | 3.1 |
| B. One expression with four `+` | 2.8 | 2.3 |
| C. `@std/text` `StringBuilder`, new per render | 83.7 | 71.7 |
| D. `@std/text` `StringBuilder`, reused | 65.3 | 66.5 |
| E. `__alloc_bytes` and `__string_to_bytes` directly | 6.1 | 4.6 |
| F. Array of parts and `Text_Join` | 44.4 | 45.2 |

And how three of them scale: K appends of 16 bytes into one string, time per
finished string, lowest of three runs:

| K (output size) | `+` | `StringBuilder` | Raw bytes |
|-----------------|-----|-----------------|-----------|
| 10 (160 B) | 6.0 µs | 99 µs | 8.5 µs |
| 100 (1.6 KB) | 53 µs | 757 µs | 62 µs |
| 1000 (16 KB) | 0.88 ms | 7.2 ms | 0.64 ms |
| 10000 (160 KB) | 171 ms | 80 ms | 6.8 ms |

(Interpreter figures. The `--vm` figures are in `raw/builders.log`; they are
within noise of these except `+` at 16 KB and 160 KB, where `--vm` was about
twice as slow.)

**The spike uses a plain string and `+`** (candidate A). Reasons:

- It is 20 to 30 times cheaper than `StringBuilder` at the size of a
  component. `StringBuilder` is written in Dryad: each `append` is a method
  call, two type checks and several intrinsic calls, all interpreted.
- `StringBuilder` runs on the interpreter even under `--vm`, because it is
  imported and because method calls take the interpreter path.
- There is nothing to dispose. A `StringBuilder` owns a buffer that must be
  released with `dispose()`.
- Candidate B is slightly cheaper still, but a template with `if` and `for`
  cannot be one expression, so A is the shape the compiler would emit.

What Dryad's string-builder primitive actually is, then: there is not one that
is fast. `+` copies the whole accumulated string on every append. That is
invisible up to about 16 KB and quadratic after it: ten times more output
cost about 200 times more time (0.88 ms to 171 ms). The intrinsics under
`StringBuilder` scale linearly and are cheap, but they need the capacity up
front or growth logic written in Dryad, and a manual free.

## `--vm` and modules

Under `dryad --vm`, a function runs as bytecode only if it is defined in the
script being run. `vm-probe/` shows it with the VM's instruction budget:

```
--- DRYAD_VM_MAX_STEPS=1000 dryad --vm vm-probe/local.dryad
Error: VM step limit exceeded (set DRYAD_VM_MAX_STEPS, 0 = unlimited)
--- DRYAD_VM_MAX_STEPS=1000 dryad --vm vm-probe/imported.dryad
100000
```

The same 100000-iteration loop trips the budget when it is local and runs to
completion when it is imported, so the imported one is not on the VM. The
timings agree: `--vm` with the component imported (12.3 µs) costs the same as
the interpreter (12.6 to 13.5 µs), and only the single-file bundle is faster
(8.7 µs).

Also, as far as I can see in the source, the `dryad` command never installs
the JIT: `JitCompiler` is only constructed in a unit test. So `--vm` here
means the bytecode VM without JIT, which is not what the architecture
document's "bytecode VM (with JIT)" suggests.

## Other things found on the way

- `+=` does not parse (`Expected ';' after expression Got '+='`), although
  `docs/language/syntax.md` in `dryadlang/source` lists it. The emitted code
  uses `out = out + ...`.
- The limits the architecture document lists hold on this Dryad version: no
  ternary (parse error), no ordering on strings (`Comparison requires numeric
  operands`), no implicit string conversion (`"a" + 5` throws), and
  additionally no indexing into a string (`s[0]` throws).
- A string intrinsic given a non-string throws (`__string_length(5)`:
  `syscall.string_length requires 1 string argument`) and the process exits
  with status 1 on both engines. There is no try/catch, so a runtime function
  that passes an unchecked prop to an intrinsic can end the process. The
  stand-in escape function checks the kind first for this reason.

## What this says about the open questions

The architecture document has three.

### Dynamic component dispatch under AOT

Answered by this spike:

- A call through a function value is rejected by `dryad compile --aot` with a
  clear error (probe 09). The limit in the document is real on this version,
  and it fails loudly, at compile time.
- The alternative the document proposes, calling components directly by name,
  does not work under AOT either. A direct call compiles and returns null
  (probe 03). This is worse than the known limit because it is silent.

Not answered, needs a second component:

- Whether an `if` chain or a key lookup that picks between two components
  gives the same output on the interpreter and the VM, and what it costs.
- Whether it works under AOT. It cannot be tested until direct calls, string
  concatenation and property reads work there, because the generated code
  would be something like

  ```dryad
  if (props.kind == "a") {
      out = out + ComponentA(childProps, null);
  } else {
      out = out + ComponentB(childProps, null);
  }
  ```

  and three of the four things that line needs (a property read, a direct
  call, a string append) are the ones probes 05, 03 and 02 show failing.
  The fourth, comparing two strings, was not tested.

### Does render speed need a Dryad-side intrinsic for escaping?

Answered, for the pure-Dryad escape function written here: yes, for anything
beyond small pages. Escaping costs 0.6 to 1.0 µs per byte, about 6 to 10 ms
for 10 KB of interpolated text, and is already about half of the render of
`Hello, World` on the interpreter (roughly 7 of 13 µs). The rest of the
render is a few microseconds.

The caveat is that this is one implementation. I do not see a faster one in
Dryad, since there is no way to look at a byte without the copy and the
per-byte intrinsic call, but someone who knows the language better might.

Not answered: what the intrinsic should be (a whole `escape` or a smaller
"find first byte in set"), and what it costs once it exists.

### Streaming or buffered responses

Not answered. No HTTP server was involved. One measurement is relevant: a
single string grown with `+` becomes quadratic somewhere between 16 KB and
160 KB, so a buffered response built as one string needs either a different
builder or bounded chunks. That is an input to the decision, not the decision.

## Limits of this spike

- One component, no children, no `if`, no `for`, no nested component.
- One machine, under load, five repetitions. Good for orders of magnitude and
  for ratios between cases, not for the second significant figure.
- The clock is `CLOCK_REALTIME`, read through `__clock_gettime()`.
- The escape function has no tests and no review. The token is not signed.
- AOT was tried as a native executable and as a companion `.so`. Nothing in
  Dryad was modified.
