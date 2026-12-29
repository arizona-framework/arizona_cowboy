# arizona_cowboy

Cowboy HTTP/WebSocket server adapter for the
[Arizona](https://github.com/arizona-framework/arizona) real-time web framework.

It implements Arizona's `arizona_server` and `arizona_req` behaviours on
[Cowboy](https://github.com/ninenines/cowboy). The contract it meets, and the conformance
suite that verifies it, are described in Arizona's
[adapter guide](https://github.com/arizona-framework/arizona/blob/main/docs/adapters.md).

## Requirements

- Erlang/OTP 28 or newer
- [Arizona](https://github.com/arizona-framework/arizona) 0.6 or newer

## Installation

Depend on both Arizona and the adapter: the adapter does not pull Arizona in
itself (Arizona's own test suites depend on it, and a dependency back would be
a cycle).

```erlang
{deps, [
    arizona,
    arizona_cowboy
]}.
```

and list both in your application's `applications`, the adapter first:

```erlang
{applications, [kernel, stdlib, arizona_cowboy, arizona]}.
```

The order matters in a release. Arizona starts its listener as it boots, which
starts the adapter when it is not running yet, but only as a `temporary`
application: should the adapter then fail for good, the node would stay up
answering `500` instead of going down to be restarted. Listed first, the release
starts it `permanent`, as it does the rest.

## Configuration

Name the adapter in the `arizona` server env; Arizona has no default:

```erlang
[{arizona, [
    {server, #{
        adapter => arizona_cowboy_server,
        transport_opts => [{port, 4040}],
        routes => [
            {live, ~"/", my_page, #{layouts => [{my_layout, render}]}},
            {ws, ~"/ws", #{}},
            {asset, ~"/assets", {priv_dir, my_app, "static/assets"}}
        ]
    }}
]}].
```

A TLS listener (`scheme => https` with a `tls` list) negotiates HTTP/2 or
HTTP/1.1 by ALPN, and a live session may open its WebSocket over HTTP/2.
Cowboy's own protocol options go in `proto_opts`; see
`arizona_cowboy_server` for the rest.

## Escapes in a URL

Requests are read the way Arizona's other adapters read them, not the way
Cowboy's own router and query parser do:

- A `%HH` escape decodes to its octet, UTF-8 or not: `/files/%FF` looks up the
  file whose name is the byte 255, and answers `404` when there is none.
- A malformed escape (`%G1`, a trailing `%4` or `%`) is kept as written, as
  browsers send such a URL as typed. A path segment holding one is matched
  whole (`/items/a%41%G1` captures `a%41%G1`), and so is a query key or value
  (`?locale=%G1` reads `%G1`), over HTTP, on the WebSocket upgrade and on a
  live navigate alike.
- In the query string `+` is a space; in a path it stays a `+`.

`arizona_cowboy_middleware` heads the listener's middleware chain, so Arizona's
route matcher sees each path before Cowboy's router does. A path no Arizona
route matches is answered `404`, one holding a malformed escape too
(`/nowhere/%G1`), as on Arizona's other adapters. On a listener whose
`proto_opts` names its own `middlewares` or `env`, and on one another framework
owns, such a path continues down the chain instead, to the routes behind it.

Middlewares named there may wrap Arizona's, by calling `arizona_cowboy_middleware:execute/2`, and
catch what an action throws, to answer with it. The adapter runs them in their order and cleans what
none of them caught before Cowboy logs it. On a listener another framework owns they get it without
the request and the cookies. If you change such a listener's `env` later, use `cowboy:set_env/3`: the
adapter keeps the list there, and `ranch:set_protocol_options/2` with an `env` of your own drops it.
What a middleware puts into the process dictionary is in the log if the request crashes.

A query string may hold at most `max_query_keys` keys (default `100`, the limit
Cowboy's own parser applies; `infinity` for none). The keys are counted once,
before anything reads the query: empty pairs are not keys, and on the WebSocket
upgrade neither are the ones Arizona's client adds (`_az_path` and the like),
though the params a page passes to `connect(endpoint, params)` are: they ride
the upgrade's query too, so they can push a page served within the limit over it
on its socket. A request to a live or controller route, or an upgrade, with more
is answered `400`, whether or not the route reads its query; asset routes never
count. A live navigate or patch to such a URL is not served in place but becomes
a full page load, which gets that `400`, so every path answers as an HTTP
request would. Roadrunner has no such cap.

## On a listener another framework owns

`arizona_cowboy_server:mount/2` serves Arizona routes on a Cowboy listener something else
started (a Nova or plain Cowboy app): put `arizona_cowboy_middleware` before the owner's router
in the listener's middlewares, and mount the routes under the listener's ref. Requests an
Arizona route matches are served exactly as on a listener this adapter started; everything else
continues down the owner's chain.

```erlang
{ok, _} = cowboy:start_clear(my_listener, [{port, 8080}], #{
    middlewares => [arizona_cowboy_middleware, cowboy_router, cowboy_handler],
    env => #{dispatch => MyDispatch}
}),
ok = arizona_cowboy_server:mount(my_listener, #{routes => ArizonaRoutes}).
```

## Guarding pages

Do not guard Arizona pages with a Cowboy middleware that checks `cowboy_req:path/1`. A WebSocket
upgrade names its page in the query and a live navigate names it in a frame, so the middleware
never sees that page's path; and `//admin/` matches the route `/admin`. Put the check in each
route's `middlewares`, which run on the page request, the upgrade and every navigate or patch. See
[Guarding a page](https://github.com/arizona-framework/arizona/blob/main/docs/architecture.md#guarding-a-page).

## Modules

| Module | Purpose |
| ------ | ------- |
| `arizona_cowboy_server` | The `arizona_server` adapter: boots, drains and stops listeners |
| `arizona_cowboy_handler` | The listener's one handler: routes with `arizona_route_table` |
| `arizona_cowboy_in_flight` | The node's requests and live sessions in flight, which a drain notifies and waits for |
| `arizona_cowboy_req` | The `arizona_req` adapter |
| `arizona_cowboy_middleware` | Serves Arizona routes ahead of any Cowboy router, on this adapter's listener or one another framework owns |

## Development

```bash
make precommit         # fmt, compile, checks, tests
make test-conformance  # Arizona's conformance suite against this checkout
make ci                # everything CI runs
make publish           # publish to Hex, docs included (maintainers)
```

`make test-conformance` clones Arizona (`ARIZONA_REF`, default its `main`)
and runs its conformance suite with this checkout linked in through
`_checkouts`.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

Apache-2.0. See [LICENSE.md](LICENSE.md).
