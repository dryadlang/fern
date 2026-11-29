# Fern architecture

Status: proposal, for review before any code is written.

## Goals as rules

| Goal | What it means in practice |
|------|---------------------------|
| Security | Contextual auto-escaping is the only way to put data in a page. Raw HTML needs an explicit `Raw(...)`, which is greppable. A strict Content-Security-Policy is on by default. Events carry a signed token. No `eval`, no string-built code at runtime. |
| Efficiency | A template compiles to a function that appends to one string builder. No virtual tree is built per request. Static parts are constants. |
| Robustness | Every input has a limit (request line, headers, body, event payload, component depth). Errors are values, never exceptions that escape a request. One bad request cannot affect another. |
| Simplicity | One way to do each thing. No plugin system, no config language, no global state. |

## Execution engines

Dryad has three: the tree-walking interpreter, the bytecode VM (with JIT) and
AOT native compilation. Fern output must behave identically on all three, and
CI runs every Fern test in each mode (the same gate Dryad uses for its
examples).

This constrains what the compiler may emit. Known limits today, to be
re-checked against the Dryad version Fern targets:

- AOT does not support calls through function values (`CALL_VALUE`). Generated
  code therefore calls components directly by name; any dynamic dispatch goes
  through a table of names resolved by a generated `if` chain or key lookup,
  verified by an AOT test before the design relies on it.
- Call depth is capped at 256. Rendering a deep tree uses an explicit stack,
  not recursion over the data.
- No try/catch: errors are returned as values.
- No implicit string conversion, no ordering on strings, no ternary operator.

The first spike (below) checks these against real AOT output before the compiler
design is final.

## Layers

```
.fern files ──compile──▶ Dryad modules ──┐
                                         ├─▶ runtime ─▶ server ─▶ browser
              hand-written Dryad ────────┘
```

1. **Compiler** (`fern build`): turns `.fern` templates into ordinary Dryad
   modules. Template syntax is a small fixed set: elements, `{expr}`, `if`,
   `for`, components, slots, `on:event`. The compiler knows where each `{expr}`
   sits (text, attribute value, URL, style) and emits the matching escape call.
   Interpolation inside `<script>` and `<style>` is a compile error.
2. **Runtime**: the escape functions, the string builder, `Raw`, document
   helpers (head, CSP nonce). Pure Dryad, no dependencies. This is the only code
   whose correctness the security claims rest on, so it stays small.
3. **Server**: routing, request limits, sessions, event endpoint. It builds on an
   HTTP server in `@std/net/http`, which is a separate pull request to
   `dryadlang/source` and lands first. Fern does not ship its own HTTP parser.
4. **Interactions**: described below.

## Components

A component is a Dryad function `Name(props, children)` returning markup. In a
`.fern` file it is declared with `component`. Props are plain values; there are
no hooks and no implicit reactivity.

## Interactions (server-driven)

There is no user-written JavaScript.

1. `on:click="Greeting.wave"` compiles to a `data-fern-on` attribute holding a
   signed token naming the handler and the component instance state it is
   allowed to touch.
2. Fern ships one small fixed client script (a few hundred bytes, served with a
   hashed nonce, covered by the CSP). It sends the event to the server and
   replaces the targeted element with the HTML that comes back.
3. The server verifies the token, enforces payload limits, runs the handler and
   re-renders only that component.

State lives on the server (session) or in signed, size-limited form fields.
Nothing the client sends is trusted except what the signature covers.

## Security checklist (applies to every PR)

- Escaping depends on context: text, quoted attribute, URL (scheme allow-list:
  `http`, `https`, `mailto`, relative), never on the caller remembering.
- CSRF: event and form tokens are bound to the session.
- Limits are explicit constants with tests at the boundary.
- Cookies: `HttpOnly`, `Secure`, `SameSite=Lax` by default.
- Every rule has a test that fails when the rule is removed (the same "red
  check" discipline Oak uses).

## Non-goals (v1)

Client-side routing, a JavaScript component model, client state libraries,
bundlers, a plugin API, WebSockets, a template language beyond the list above.

## Roadmap

Each step is its own pull request.

1. This document and the skeleton.
2. **HTTP server in `@std/net/http`** (`dryadlang/source`): HTTP/1.1, strict
   limits, tests. Prerequisite for the server layer.
3. **Spike**: hand-write what the compiler would emit for one component and run
   it on interpreter, VM and AOT; measure render cost per request.
4. **Runtime**: escaping, string builder, `Raw`, with conformance tests for XSS
   vectors.
5. **Compiler**: `.fern` to Dryad, with error messages that point at the
   template line.
6. **Server layer**: routing, sessions, CSP, limits.
7. **Interactions**: event endpoint, signed tokens, the client script.
8. Docs site section and an example app.

## Open questions

- Dynamic component dispatch under AOT (see Execution engines).
- Whether render speed needs a Dryad-side intrinsic for escaping; decided by
  step 3's measurements, not assumed.
- Streaming responses (flush head early) versus buffered, for v1.

## Testing

Every package has tests and CI enforces 80% coverage (organization rule). This
repository has no code yet, so it has no test script; the first code PR adds the
test runner and the three-engine gate together.
