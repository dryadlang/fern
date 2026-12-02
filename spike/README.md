# Spike: hand-written compiler output for `Greeting`

Roadmap step 3 of [docs/architecture.md](../docs/architecture.md): hand-write
what the `.fern` to Dryad compiler would emit for one component, run it on the
interpreter, the bytecode VM and AOT, and measure the render cost per call.

This directory is an experiment. Nothing in it is library code, nothing here is
exported by the package, and the escape function and the event token are
stand-ins that must not be reused. It has no tests; the test runner and the
three-engine gate arrive with the first code PR, as the architecture document
says.

What was found, with the numbers, is in [RESULTS.md](RESULTS.md).

## Files

| File | What it is |
|------|------------|
| `greeting.dryad` | The hand-written module: a stand-in runtime (escape function, placeholder token) and the code the compiler would emit for `Greeting`. |
| `driver.dryad` | Calls `Greeting` N times per case, prints the markup and counts on stdout and the timing on stderr. |
| `builders.dryad` | Compares six ways of building the same string in Dryad, and how three of them scale with output size. |
| `aot-probes/` | Eleven minimal scripts, one construct each, run on all three engines. |
| `vm-probe/` | Three files showing which engine runs an imported function under `--vm`. |
| `run.sh` | Runs everything and writes logs to `spike/out/` (git-ignored). |
| `raw/` | The logs of the run reported in `RESULTS.md`. |

## The component

From the top-level `README.md`:

```fern
component Greeting(name) {
  <section class="card">
    <h1>Hello, {name}</h1>
    <button on:click="Greeting.wave">Wave</button>
  </section>
}
```

What `greeting.dryad` emits for it:

```dryad
function Greeting(props, children) {
    let out = "<section class=\"card\"><h1>Hello, ";
    out = out + Fern_EscapeText(props.name);
    out = out + "</h1><button data-fern-on=\"click:";
    out = out + Fern_SpikeEventToken("Greeting.wave");
    out = out + "\">Wave</button></section>";
    return out;
}
```

### Calling convention

`Greeting(props, children)` returns the markup as a string.

- `props` is an object with one key per declared prop: `{ name: "World" }`.
- `children` is the markup string for the default slot, or `null`. `Greeting`
  has no slot and ignores it.
- A render cannot fail, so it returns the string alone, not `[value, error]`.

### How each rule shows up in the code

| Rule in the architecture document | In `greeting.dryad` |
|-----------------------------------|---------------------|
| Appends to one string builder, no tree | One local string, five appends. No array, object or node is built for the markup. See "String building" in `RESULTS.md` for why this is a plain string and not `@std/text`'s `StringBuilder`. |
| Static parts are constants | Three string literals. Each is stored once in the function's constant pool; a render appends them and never rebuilds or escapes them. |
| Contextual escaping | `{name}` is in HTML text, so it goes through `Fern_EscapeText` (`&`, `<`, `>`, `"`, `'`). Stand-in for the runtime of step 4. |
| Events carry a signed token | `on:click="Greeting.wave"` becomes `data-fern-on="click:<token>"`. The token is a fixed placeholder, `UNSIGNED-SPIKE-PLACEHOLDER.Greeting.wave`. Signing is step 7 and out of scope here. It is appended as its own segment because the real token is bound to the session and cannot be a compile-time constant. |
| No `eval`, no string-built code | Nothing to enforce in the emitted code: Dryad has no `eval`. Neither the interpreter's native functions (only `print`) nor its intrinsic registry has a way to run a string as code. |
| No `CALL_VALUE` | Every call is to a function by name. `dryad compile --aot` stops with `unsupported opcode CALL_VALUE` when one is present (`aot-probes/09_call_value.dryad`), and it lowers this file without that error. |
| Call depth under 256 | A render is two frames deep: `Greeting`, then `Fern_EscapeText` or `Fern_SpikeEventToken`. No recursion. |
| No try/catch, errors as values | None used. `Fern_EscapeText` checks the kind of its argument before calling any string intrinsic, because those throw on a non-string and nothing can catch the throw. |
| No implicit string conversion, no ternary | Integers are formatted with `__int_to_string`. Branches are `if` statements. |

Two things the spike assumed that the architecture document does not decide:

- Whitespace between elements in the template is dropped.
- A non-string value in `{...}` renders as its decimal form when it is an
  integer and as the empty string otherwise.

## Reproducing

Build Dryad in Release mode, then point `DRYAD` at the binary:

```sh
# in a checkout of dryadlang/source
cmake -S src -B src/build-release -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build src/build-release --parallel

# in this repository
export DRYAD=/path/to/source/src/build-release/bin/dryad
spike/run.sh check      # same output on every engine? (seconds)
spike/run.sh probes     # the AOT probes and the --vm probe (seconds)
spike/run.sh builders   # string building comparison (about a minute)
spike/run.sh bench      # timings, 5 repetitions (about 11 minutes here)
spike/run.sh all        # all of the above
```

By hand:

```sh
$DRYAD spike/driver.dryad 100000 plain          # interpreter
$DRYAD --vm spike/driver.dryad 100000 plain     # --vm, component imported
$DRYAD compile <file> --aot --link --executable -o <out>   # AOT
```

### The four configurations

Under `--vm`, only the functions defined in the script being run execute as
bytecode. A function imported from another module still runs on the
interpreter (see `RESULTS.md`). `driver.dryad` imports `Greeting`, so with
`--vm` alone the VM would never run the component. `run.sh` therefore also
builds a single-file bundle, `greeting.dryad` followed by `driver.dryad`
without its import line, and measures both shapes on both engines:

| Configuration | Command | The component runs on |
|---------------|---------|-----------------------|
| `interp-modules` | `dryad driver.dryad` | interpreter |
| `vm-modules` | `dryad --vm driver.dryad` | interpreter (only the driver is bytecode) |
| `interp-bundle` | `dryad greeting_bundle.dryad` | interpreter |
| `vm-bundle` | `dryad --vm greeting_bundle.dryad` | bytecode VM |

### How time is measured

The driver reads `__clock_gettime()` before and after the loop of N calls and
writes the difference to stderr. It is the only clock Dryad exposes
(`@std/net/http` uses it for its timeouts), and it reads `CLOCK_REALTIME`, not
a monotonic clock. Each (configuration, case, N) runs in its own process, five
times; `run.sh` also records the wall-clock time of the whole process as a
cross-check. The loop builds a new props object on every call, as a request
would. The `noop` case has the same loop, props object and call but renders
nothing, so it shows how much of each figure is not rendering.
