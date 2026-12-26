# Checks

## The box test

Every box gets a NixOS VM test, `checks.<system>.box-<service>`. It boots the
box together with the boxes it talks to and fails if:

- a unit or container does not start,
- a file in the box or its data directory belongs to the wrong user,
- a unit in `confine` gets out of its sandbox,
- a declared port or connection does not work,
- a health endpoint does not answer with one of its status codes,
- a LAN port does not answer.

With `bulkhead.checks.proxy` set, the test also boots a box that declares no
connections and makes sure the proxy lets it through nowhere. Set
`bulkhead.checks.enable = false` to get no checks at all.

## Health

Every box declares how to tell that its service works, or why nothing can. A
host that runs a box with neither fails evaluation.

```nix
health.endpoints.http.path = "/healthz";      # port name in `ports`, path that answers a GET
health.endpoints.admin = {
  path = "/";
  status = [401];                             # default [200]; redirects are not followed
};
```

```nix
health.none = "a timer runs it once a day and it serves no port";
```

The test requests each endpoint as the proxy user, with the `Host` the proxy
passes on. The endpoint has 300 seconds to answer with one of its codes and has
to do so again 10 seconds later, which catches a program that crashes and
restarts.

A pod with `test.containers` runs a stand-in in its test, so the test cannot
prove that the real image starts. Such a pod states that on each endpoint:

```nix
health.endpoints.http = {
  path = "/";
  untested = "the container needs a USB dongle, and a stand-in replaces it";
};
```

The test then prints the reason and skips the request. Any box may set
`untested` on an endpoint that cannot answer without the internet or without
its data.

bulkhead itself watches nothing on a running host. The importing flake reads
`flake.services.<name>.health` and derives its probes and alerts from it.

## Your own test script

A service adds its own test in `test`:

```nix
test = {
  box = { ... };                         # NixOS box: extra module, only in the test
  containers = { pkgs, edges }: { ... }; # pod: replaces containers of the same name, only in the test
  script = "...";                        # Python for the NixOS test driver
  timeout = 600;                         # seconds for the whole script
};
```

`box` and `containers` apply only in the test. Real hosts never see them.
`script` is a string, or a function of `{ pkgs, ports, edges }` that returns
one. It runs after the isolation tests as the subtest `<service> works`, and
fails the check if it raises or runs past `timeout`.

The script has these names available:

| name | what it is |
|---|---|
| `box` | the box under test |
| `boxes` | every box in the test, by service name |
| `host` | the test driver's machine object for the test host |
| `as_proxy(cmd)` | runs `cmd` on the test host as the proxy user and returns the output |
| `subtest` | the test driver's `subtest` |

A box has `name`, `address`, `host_address` and `ports` (port name to number),
and these methods:

- `succeed`, `fail`, `execute` and `wait_until_succeeds(cmd, timeout=300)` run
  `cmd` with `sh` inside the box, with the same return values and errors as
  the test driver's methods of the same name. In a NixOS box they run as root. In a pod they run in a probe
  container, or in the container you pass as `container="<name>"`.
- `wait_for_unit(unit)` waits for a unit in a NixOS box.
- `connects(target, port)` returns whether the box can open a TCP connection
  to the named port of the box `target`.

All of these count against the script's `timeout`.

linkding's script loads the login page and checks that the bookmark table on
the postgres box belongs to linkding:

```nix
test.script = ''
  box.wait_for_unit("linkding.service")
  as_proxy(f"curl -fsS -o /dev/null http://{box.address}:{box.ports['http']}/login/")
  owner = boxes["postgres"].succeed(
      "runuser -u postgres -- psql -d linkding -tAc "
      "\"select tableowner from pg_tables where tablename = 'bookmarks_bookmark'\""
  ).strip()
  assert owner == "linkding", owner
'';
```

## Secrets in a test

The test host decrypts secrets the same way a real host does. At build time
the check picks one value per secret file:

1. the secret's `test` value, if it has one,
2. otherwise whatever its generator produces,
3. otherwise `test-credential@example.org`.

It encrypts that value to bulkhead's test key,
`flake-module/test-only-age-identity.txt`, and agenix decrypts it on the test
host through `bulkhead-agenix-rekey`. Only the encrypted value ends up in the
Nix store.

The test key is public. Never encrypt a real secret to it. Only the checks use
it, so no real host can decrypt with it.

Generators come from `bulkhead.checks.generators`, which includes
agenix-rekey's `alnum`, `base64`, `hex` and `passphrase`. If your fleet defines
its own generators, set this option from a host's `age.generators`. A generator
that reads other secrets (`dependencies`) cannot run during a build, so its
secret needs a `test` value.

If your flake pins agenix, point bulkhead at it with
`inputs.bulkhead.inputs.agenix.follows = "agenix"`.

## bulkhead's own checks

A box cannot change the firewall, its user ID mapping, its capabilities or its
system call filter. Evaluation fails if a host module tries. Because of that,
this repository tests these parts once, on a set of fixture boxes that cover
every kind of declaration, instead of in every box test.

| check | what it does |
|---|---|
| `fence` (`just fence`) | probes the firewall and isolation of every fixture box |
| `box-<fixture>` (`just box box-check-b`) | the box test for one fixture |
| `examples` (`just test`) | evaluates a host with all fixtures and their box systems |
| `deploy` | deploys a box into its profile the way the deploy-rs adapter does |
| `stale-profiles` | removes the profiles of boxes a host no longer runs |
| `firewall-reload` | adds a box to a host and fails if a running box restarts |
| `cross-host-edges` | pins the proxy entry points for boxes on other hosts |
| `service-domains` | pins the domains of services that run outside a box |
| `importer` | pins what a flake without boxes gets from bulkhead |
