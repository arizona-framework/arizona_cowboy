# Contributing to arizona_cowboy

1. [Setup](#setup)
1. [Workflow](#workflow)
1. [License](#license)
1. [Reporting a bug](#reporting-a-bug)
1. [Requesting or implementing a feature](#requesting-or-implementing-a-feature)
1. [Submitting your changes](#submitting-your-changes)
   1. [Code Style](#code-style)
   1. [Committing your changes](#committing-your-changes)
   1. [Pull requests and branching](#pull-requests-and-branching)
   1. [Credits](#credits)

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

## License

arizona_cowboy is licensed under the [Apache License Version 2.0](LICENSE.md), for all code.

## Reporting a bug

arizona_cowboy is not perfect software and will be buggy.

Bugs can be reported via
[GitHub issues: bug report](https://github.com/arizona-framework/arizona_cowboy/issues/new?template=bug_report.md).

Some contributors and maintainers may be unpaid developers working on arizona_cowboy, in their own time,
with limited resources. We ask for respect and understanding, and will provide the same back.

If your contribution is an actual bug fix, we ask you to include tests that not only show the issue
is solved, but also help prevent future regressions related to it.

## Requesting or implementing a feature

Before requesting or implementing a new feature, do the following:

- search, in existing [issues](https://github.com/arizona-framework/arizona_cowboy/issues) (open or closed),
whether the feature might already be in the works, or has already been rejected,
- make sure you're using the latest software release (or even the latest code, if you're going for
_bleeding edge_).

If this is done, open up a
[GitHub issues: feature request](https://github.com/arizona-framework/arizona_cowboy/issues/new?template=feature_request.md).

We may discuss details with you regarding the implementation, and its inclusion within the project.

We try to have as many of arizona_cowboy's features tested as possible. Everything that a user can do,
and is repeatable in any way, should be tested.

## Submitting your changes

### Code Style

- run `make fmt` (`make precommit` does): `erlfmt` enforces no trailing whitespace, 4-space
  indentation, and a 100-character soft line limit
- write small functions whenever possible, and use descriptive names for functions and variables
- comment tricky or non-obvious decisions made to explain their rationale
- prefer modern OTP idioms — sigils for binary literals (`~"..."`),
  triple-quoted multi-line strings (`"""..."""`), `maybe` expressions
  for nested case chains, body recursion (cons on the way out) over
  `lists:reverse(Acc)`, binary keys for wire-derived data (no
  `binary_to_atom` on parsed names)

### Committing your changes

Pull requests are squash-merged into `main`.

Commit messages use a plain imperative subject line — no
`feat:`/`fix:`/`chore:` semantic prefixes. Subject only, no body
unless the change genuinely needs explanation (a one-line subject
beats a paragraph of preamble).

While it's OK (and expected) for your commit messages to relate the
*why* of a given change, be aware that the final commit (the merge
one) will be the PR title — so make it specific. This also helps
automated changelog generation.

### Pull requests and branching

Work on a branch of your fork, and open the pull request against `main`.

All fixes to arizona_cowboy end up requiring a +1 from one or more of the project's maintainers.

During the review process, you may be asked to correct or edit a few things before it is
merged. Do send edits as individual commits to allow for gradual and partial reviews to be
done by reviewers.

### Credits

arizona_cowboy has been improved by
[many contributors](https://github.com/arizona-framework/arizona_cowboy/graphs/contributors)!
