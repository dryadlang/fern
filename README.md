# Fern

A native web library for [Dryad](https://github.com/dryadlang/source): server-side
rendering with React-like components, no JavaScript to write.

Fern has four goals, in this order when they conflict:

1. **Security.** Output is escaped by construction; the unsafe path is explicit and rare.
2. **Efficiency.** Rendering is string building in compiled code, not an object tree walked at request time.
3. **Robustness.** Bounded inputs, errors as values, nothing that can take the server down.
4. **Simplicity.** A small surface. If a feature needs a paragraph to justify, it waits.

Fern runs on all three Dryad execution engines (interpreter, bytecode VM and AOT).
That is a rule, not a hope: see [docs/architecture.md](docs/architecture.md).

## Status

Design only. This repository currently holds the architecture document and the
package manifest; there is no code yet, so nothing to install. The first
implementation step is listed in the roadmap.

## Engine coverage

What each Dryad engine does today with the things Fern needs. Each row is one
small program in [coverage/probes](coverage/probes), run on all three engines.

<!-- coverage:start -->
Of 13 probes, the interpreter runs 12, the bytecode VM 9 and AOT 1.
Measured on 2026-12-31 with dryad 2.0.0 (`main` at `cfb8ed6`).

| | Interpreter | Bytecode VM | AOT |
|:--|:--|:--|:--|
| **Rendering a component** | | | |
| [Markup as a string constant](coverage/probes/01_markup_literal.dryad) | 🟩 | 🟩 | 🟥 does not build |
| [Appending to the output string](coverage/probes/02_append.dryad) | 🟩 | 🟩 | 🟥 prints `0` |
| [Reading a prop](coverage/probes/03_props.dryad) | 🟩 | 🟩 | 🟥 prints `0` |
| [Branches and loops](coverage/probes/04_branch_loop.dryad) | 🟩 | 🟩 | 🟩 |
| [A list of items](coverage/probes/05_list.dryad) | 🟩 | 🟩 | 🟥 prints `0` |
| [Calling an intrinsic](coverage/probes/06_intrinsic.dryad) | 🟩 | 🟩 | 🟥 prints `null` |
| [Escaping text](coverage/probes/07_escape.dryad) | 🟩 | 🟩 | 🟥 prints `null` |
| **Composing components** | | | |
| [Calling a component by name](coverage/probes/08_call.dryad) | 🟩 | 🟩 | 🟥 prints `null` |
| [Calling a component in another module](coverage/probes/09_import.dryad) | 🟩 | 🟨 interpreter runs it | 🟥 prints `null` |
| [Passing a handler as a value](coverage/probes/10_function_value.dryad) | 🟩 | 🟩 | 🟥 does not build |
| [Calling a method](coverage/probes/11_method.dryad) | 🟩 | 🟨 interpreter runs it | 🟥 does not build |
| **Serving requests** | | | |
| [Answering an HTTP request](coverage/probes/12_http.dryad) | 🟩 | 🟨 interpreter runs it | 🟥 does not build |
| [Surviving an error in a handler](coverage/probes/13_catch.dryad) | 🟥 does not parse | 🟥 does not parse | 🟥 does not parse |

- 🟩 runs on that engine and prints the right answer.
- 🟨 prints the right answer under `--vm`, but the interpreter is what ran it.
- 🟥 does not run, or prints something else.
<!-- coverage:end -->

To measure again: `DRYAD=/path/to/dryad coverage/run.sh --write`.

## What it will look like

```fern
component Greeting(name) {
  <section class="card">
    <h1>Hello, {name}</h1>
    <button on:click="Greeting.wave">Wave</button>
  </section>
}
```

`.fern` files are compiled ahead of time to plain Dryad. `{name}` is escaped for
the place it appears (text, attribute, URL). Events are sent to the server, which
answers with an HTML patch.

## Install (once released)

```sh
oak add fern
```

## License

MIT
