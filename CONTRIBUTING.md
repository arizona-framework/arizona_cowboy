# Contributing to arizona_cowboy

How to report a bug, request a feature and submit your changes is in the
[contributing guide of arizona-framework](https://github.com/arizona-framework/.github/blob/main/CONTRIBUTING.md).
This page has what is special here.

## Setup

See `.tool-versions` for the required Erlang/OTP and rebar3 versions
(install via [mise](https://mise.jdx.dev/) or
[asdf](https://asdf-vm.com/)).

```bash
git clone https://github.com/arizona-framework/arizona_cowboy.git
cd arizona_cowboy
make compile
```

## Workflow

Two commands cover day-to-day development:

- **`make precommit`** -- run before every commit. Formats the code,
  compiles, and runs the eunit and Common Test suites.
- **`make ci`** -- run before pushing, with your work committed: it fails on
  uncommitted changes. Checks the formatting, runs elvis,
  hank, xref and dialyzer, the test suites, Arizona's conformance suite
  against this checkout, and builds the docs.

Arizona's conformance suite is what verifies the adapter.
`make test-conformance` runs it alone: it clones Arizona from GitHub, each
time anew, next to this repository. The contract it checks is in Arizona's
[docs/adapters.md](https://github.com/arizona-framework/arizona/blob/main/docs/adapters.md).

See the `Makefile` for the other targets.
