# Checks

Every box gets a NixOS VM test, `checks.<system>.box-<service>`. It boots the
box next to the boxes it reaches, and fails when a part the box brings itself
breaks a requirement of the `service-boxes` specification: a unit or container
does not start, a file in the box's layer or data has a foreign owner, a
confined unit leaves its sandbox, a declared port or edge does not connect, or
a LAN port does not answer. With `bulkhead.checks.proxy` set, the test also
runs a box without edges and checks that the proxy refuses it every route. A
flake that sets `bulkhead.checks.enable = false` gets no checks.

## A service's own test

A service states what working means for it in `test`:

```nix
test = {
  box = { ... };                         # NixOS box: a module the box takes in its check
  containers = { pkgs, edges }: { ... }; # pod: containers that replace the pod's of the same name
  script = "...";                        # Python for the NixOS test driver
  timeout = 600;                         # seconds for the whole script
};
```

`box` and `containers` apply in the check only; every other host runs the box
without them. `script` is a string, or a function of `{ pkgs, ports, edges }`
that returns one. The check runs it after its isolation subtests, as the
subtest `<service> works`, and fails when it raises or runs past `timeout`.
The script receives these names:

| name | what it is |
|---|---|
| `box` | the handle of the box under test |
| `boxes` | the handles of every box the check boots, by service name |
| `host` | the test driver's machine object of the test host |
| `as_proxy(cmd)` | runs `cmd` on the test host as the proxy's user and returns its output |
| `subtest` | the test driver's `subtest` |

A handle has `name`, `address`, `host_address` and `ports` (port name to
number). Its methods `succeed`, `fail`, `execute` and
`wait_until_succeeds(cmd, timeout=300)` run `cmd` through `sh` in the box,
with the test driver's semantics: in a NixOS box as root, in a pod in a probe
container, or with `container="<name>"` in that container of the pod.
`wait_for_unit(unit)` waits for a unit of a NixOS box, and
`connects(target, port)` tells whether the box opens a TCP connection to the
named port of the handle `target`. Every method and `as_proxy` spend from the
script's `timeout`. linkding's script in `examples/shared-postgres` asks for
its login page and for the owner of its bookmark table on the postgres box:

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

## Credentials in a check

The test host decrypts the boxes' credentials as a fleet host does. At build
time, the check makes one value per credential file: the `test` value of a
credential that names the file, else the output of its generator, else
`test-credential@example.org`. It encrypts the value to bulkhead's test
identity, `flake-module/test-only-age-identity.txt`, and agenix decrypts it on
the test host through `bulkhead-agenix-rekey`, with the owner and mode the
adapter sets. Only the encrypted value reaches the store, and it stays the same
until the derivation that made it changes.

The test identity is public. Never encrypt a real secret to it. No module
outside the checks names it, so no fleet host can decrypt with it. A
credential's generator may name one of `bulkhead.checks.generators`, which
holds agenix-rekey's `alnum`, `base64`, `hex` and `passphrase`; a fleet with
its own generators sets the option from a host's `age.generators`. A generator
that reads other secrets (`dependencies`) cannot run in a build: its credential
needs a `test` value, or the check fails to evaluate. A flake that pins agenix
itself points bulkhead's input at it with
`inputs.bulkhead.inputs.agenix.follows = "agenix"`.

## bulkhead's own checks

No box can change what bulkhead sets up around it: the fence, the ID map, the
capability set and the system call filter. A host module that changes a box's
container or the unit that loads the fence fails evaluation. This repository
probes these parts once, in `checks.<system>.fence` (`just fence`), on fixture
boxes that cover every variant of a box declaration. It also checks its
fixtures one by one (`just box box-check-b`), evaluates a host that runs
all of them and their box systems (`just test`), and deploys a box into its
profile the way the deploy-rs adapter does (`checks.<system>.deploy`).
`checks.<system>.stale-profiles` removes the profiles of boxes a host no longer
runs, and `checks.<system>.firewall-reload` switches a host to a system with
one more box and fails when a running box restarts. The evaluation checks
`cross-host-edges`, `service-domains` and `importer` pin the cross-host entry
points, the domains of native services, and what a flake without boxes gets
from bulkhead.
