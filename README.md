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
