MAKEFLAGS += -j$(shell nproc)

# Force bash so recipes using `set -o pipefail` (check-hank, check-doc) work
# on systems where /bin/sh is dash (Debian/Ubuntu CI runners).
SHELL := /bin/bash

.PHONY: all ci precommit compile compile-test \
	fmt \
	check check-dirty check-fast check-erl check-fmt check-lint check-hank check-xref check-dialyzer \
	test test-eunit test-ct test-erl test-conformance test-older-arizona \
	cover cover-erl \
	doc doc-erl publish \
	clean

all: ci

ci:
	$(MAKE) compile
	$(MAKE) check-dirty
	$(MAKE) check-erl
	$(MAKE) test-erl
	$(MAKE) test-conformance
	$(MAKE) doc-erl

check-dirty:
	@git diff --quiet || (echo "Error: uncommitted changes after build (run make precommit and commit artifacts)" && git diff --name-only && exit 1)

precommit:
	$(MAKE) fmt
	$(MAKE) compile
	$(MAKE) check-fmt
	$(MAKE) test-erl

compile: compile-test
	rebar3 compile

compile-test:
	rebar3 as test compile

fmt:
	rebar3 fmt

check: check-erl

check-fast: check-fmt

check-erl:
	$(MAKE) check-fmt
	$(MAKE) check-lint
	$(MAKE) check-hank
	$(MAKE) check-xref
	$(MAKE) check-dialyzer

check-fmt:
	rebar3 fmt --check

check-lint:
	rebar3 lint

check-hank:
	@set -o pipefail; rebar3 hank 2>&1 | tee /dev/stderr | \
		(! grep -q "no longer needed")

check-xref:
	rebar3 as test xref

check-dialyzer:
	rebar3 as test dialyzer

test: test-erl

test-eunit:
	rebar3 as test eunit

test-ct:
	rebar3 as test ct

test-erl:
	rebar3 as test test

# Arizona's conformance suite, run against this checkout: arizona's test profile
# depends on this package, and a link in `lib` swaps in the local tree. There it
# counts as arizona's own, so rebar3 measures its coverage, and only its.
ARIZONA_REPO ?= https://github.com/arizona-framework/arizona.git
ARIZONA_REF ?= main
ARIZONA_DIR ?= $(CURDIR)/../.arizona_cowboy-conformance

test-conformance:
	rm -rf $(ARIZONA_DIR)
	git clone --quiet --depth 1 --branch $(ARIZONA_REF) $(ARIZONA_REPO) $(ARIZONA_DIR)
	mkdir -p $(ARIZONA_DIR)/lib _build/test/cover
	ln -s $(CURDIR) $(ARIZONA_DIR)/lib/arizona_cowboy
	echo '{cover_excl_apps, [arizona]}.' >> $(ARIZONA_DIR)/rebar.config
	cd $(ARIZONA_DIR) && ARIZONA_CONFORMANCE_DRIVER=arizona_conformance_cowboy \
		rebar3 as test ct --cover --suite=test/arizona_server_conformance_SUITE
	cp $(ARIZONA_DIR)/_build/test/cover/ct.coverdata _build/test/cover/conformance.coverdata

# This checkout's own suites beside an older arizona, whose version nothing holds a user to: the
# adapter must start, serve and keep the values out of the log with it as well. In a copy, since
# rebar3 takes the version from `rebar.config`.
ARIZONA_VERSION ?= 0.5.1
OLDER_DIR ?= $(CURDIR)/../.arizona_cowboy-older

test-older-arizona:
	rm -rf $(OLDER_DIR)
	mkdir -p $(OLDER_DIR)
	git ls-files -z | xargs -0 cp --parents -t $(OLDER_DIR)
	sed -i 's/{arizona, "[^"]*"}/{arizona, "$(ARIZONA_VERSION)"}/' $(OLDER_DIR)/rebar.config
	cd $(OLDER_DIR) && rebar3 as test ct --cover=false

# Over what `test-erl` and `test-conformance` reached together. The first alone
# covers little of the adapter.
cover: cover-erl

cover-erl:
	rebar3 as test check_cover

doc: doc-erl

doc-erl:
	rebar3 doc

# Publishes to Hex: shows the package and asks, Enter meaning yes (`ARGS=docs`
# publishes the docs alone and never asks). In the docs profile, so the docs resolve
# arizona's modules; the package's own requirements come from the default profile. Run
# it alone: make runs targets in parallel, so it would not wait for another one.
publish:
	@[ "$(MAKECMDGOALS)" = publish ] && test -t 0 || { echo "run 'make publish' alone, in a terminal"; exit 1; }
	rebar3 as docs hex publish $(ARGS)

clean:
	rebar3 clean
	rm -rf _build
