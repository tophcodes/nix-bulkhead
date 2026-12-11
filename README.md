# nix-bulkhead

Isolated containers for services on NixOS hosts. bulkhead separates every
service from the host and from every other service, and checks that
the isolation holds.

Each service declares its box, a NixOS container or a set of podman
containers, and the host derives everything else from that declaration.

bulkhead comes from a private fleet of four NixOS hosts, where it runs 37
services.

[docs/comparison.md](docs/comparison.md) sets bulkhead against
docker-compose, Kubernetes, Nomad and the upstream NixOS container modules.
[docs/security.md](docs/security.md) lists what a box guards against.

## What a service declares

An excerpt of linkding's declaration:

```nix
flake.boxes.linkding = {
  domain.name = "links.example.org";
  ports.http = 9090;
  # linkding opens connections to the postgres service's `postgres` port.
  reaches = [
    {
      service = "postgres";
      port = "postgres";
    }
  ];
  # ...
  # The database password. The postgres box decrypts the same file.
  credentials.db-password = {
    file = ./secrets/linkding-db-password.age;
    generator.script = "alnum";
  };

  box = {
    config,
    ports,
    edges,
    ...
  }: let
    # edges.postgres.postgres is "<address>:<port>" of the postgres box.
    postgres = lib.splitString ":" edges.postgres.postgres;
  in {
    # ...
    services.linkding = {
      enable = true;
      address = "0.0.0.0";
      port = ports.http;
      database = {
        type = "postgres";
        host = lib.head postgres;
        port = lib.toInt (lib.last postgres);
      };
      # ...
    };
  };
};
```

`box` is a plain NixOS module, evaluated as the container's own NixOS system,
apart from the host, with the package set `bulkhead.boxSystem` sets for the
fleet. The full declaration also sets `box.credentialFiles`, which
writes the password into an environment file for linkding. Past that option,
the declaration adds no vocabulary on top of NixOS or podman, so upstream
examples apply without translation. A host runs the service by importing
`flake.modules.nixos.linkding`.
[examples/shared-postgres](examples/shared-postgres/) holds the full
declaration, and the `postgres` and `freshrss` boxes next to it.

## What the host derives from it

- **Placement.** The box's veth addresses (a /30 in `10.250.0.0/16`), its
  machine name and its UID base derive from the service name. Nobody writes a
  number, and the host asserts that no two boxes collide.
- **The fence.** A separate nftables table admits the proxy and every
  declared edge, drops packets with a forged source at the box's veth, and
  keeps a box away from private addresses past its host. A box reaches public
  addresses only when its service declares `internet = true`; the host drops
  and counts every other attempt. A box reaches
  another host only through a cross-host entry point of that host's proxy,
  which serves one domain to one tailnet address.
- **LAN segments.** A box that discovers peers by multicast joins a VLAN
  bridge as a separate device. A bridge-family table pins its MAC and IPv4
  address and limits it to its segment.
- **Confinement.** The units named in `confine` run under systemd's
  `confinement`, so each one sees only its own closure. Each also starts
  from bulkhead's hardening baseline of sandbox directives. A directive the
  service's NixOS module or the box sets replaces the baseline's value for
  that directive alone.
- **Priority tiers and sizes.** `critical`, `normal` and `bulk` map to slices
  with CPU and I/O weights of 1000, 100 and 10 and to OOM score adjustments.
  Each box runs in its own slice below its tier's slice, bounded by the memory
  and process limit its host's `bulkhead.sizes` grants the service's `size`:
  `sm`, `md` (the default), `lg` or `xl`, or a size the host adds.
- **Credentials.** Encrypted files are decrypted on the host and handed in
  read-only, as systemd credentials for a NixOS box and as files under
  `/run/secrets` for a pod.

## What the example host gets

`nixosConfigurations.example` runs the fixtures of this repository and the
three boxes of [examples/shared-postgres](examples/shared-postgres/).
linkding and freshrss each reach the `postgres` box. Neither app reaches the
other, and the database reaches neither app.
The table and the excerpt of its nftables file below are generated from that
host, and `just example-output` regenerates them.

<!-- example-output:begin -->
| service | host | domain | box address | UID range | reaches |
| --- | --- | --- | --- | --- | --- |
| postgres | example | none | 10.250.98.74 | 557907968 to 557973503 | none |
| linkding | example | links.example.org | 10.250.213.58 | 589496320 to 589561855 | postgres:5432 |
| freshrss | example | rss.example.org | 10.250.146.30 | 863895552 to 863961087 | postgres:5432 |

```nft
table inet boxes {
  ...
  chain prerouting {
    ...
    iifname "ve-freshrss" ip saddr != 10.250.146.30 counter name spoofed drop
    iifname "ve-linkding" ip saddr != 10.250.213.58 counter name spoofed drop
    iifname "ve-postgres" ip saddr != 10.250.98.74 counter name spoofed drop
  }
  ...
  chain forward {
    ...
    iifname "ve-*" ct state new ip daddr != @addresses ip daddr { 10.0.0.0/8, 100.64.0.0/10, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 } counter name private drop
    ...
    ip saddr 10.250.146.30 ip daddr 10.250.98.74 tcp dport 5432 accept
    ip saddr 10.250.213.58 ip daddr 10.250.98.74 tcp dport 5432 accept
    drop
  }
  ...
}
```
<!-- example-output:end -->

## Using it from another flake

```nix
{
  inputs.bulkhead.url = "github:tophcodes/nix-bulkhead";

  outputs = inputs:
    inputs.flake-parts.lib.mkFlake {inherit inputs;} {
      imports = [
        inputs.flake-parts.flakeModules.modules
        inputs.bulkhead.flakeModules.default
      ];
    };
}
```

bulkhead runs the boxes and their fence. It configures no reverse proxy and
no secret backend: it writes what those need into its own options, and the
importing flake translates them for the tools it runs. An importing flake can
also add fields to `flake.services` and its own runtimes. The
`service-modules` specification in [`openspec/specs`](openspec/specs) lists
these options and which side sets each.

Two adapters translate those options for common tools:
`bulkhead-traefik` serves the boxes through Traefik, and
`bulkhead-agenix-rekey` decrypts their secrets with agenix.
[docs/adapters.md](docs/adapters.md) describes both.

## Deploying boxes

A host's system holds no box. Each NixOS box starts from its own profile,
`/nix/var/nix/profiles/per-container/<machine>/system`, so a change inside one
box deploys that box alone and leaves the host's system as it was.
`flake.boxSystems.<host>.<service>` holds the system of each NixOS box a host
in `flake.nixosConfigurations` imports.

`bulkhead.boxSystem` sets what the boxes are evaluated with: `nixpkgs`,
`overlays`, `config`, `timeZone` and `system`, for the fleet and, under
`hosts.<host>`, for one host. A host whose own nixpkgs or time zone differs
fails its evaluation. A box that needs another nixpkgs, overlays or nixpkgs
configuration sets `boxSystem` in its declaration.

Host and box agree on a contract, a hash over what both derive from the box's
declaration: its placement, ports, edges, credentials and data directory. The
host refuses to start a box system built for another contract, and a box
deploy for another contract fails. A change to `reaches` or `ports` therefore
needs a host deploy before the box deploy. A box without a profile is skipped
at boot and starts with its first deploy; a host removes the profiles of boxes
it no longer runs.

With deploy-rs, `config.bulkhead.lib.deployRsProfiles` returns a profile
`box-<service>` per box of a host and their order after the host's system
profile:

```nix
flake.deploy.nodes.alpha = let
  boxes = config.bulkhead.lib.deployRsProfiles {
    host = "alpha";
    deployRs = inputs.deploy-rs.lib.x86_64-linux;
  };
in {
  hostname = "alpha";
  profiles = {system = { /* ... */ };} // boxes.profiles;
  profilesOrder = ["system"] ++ boxes.order;
};
```

`deploy .#alpha.box-linkding` evaluates, builds and activates linkding alone.
The activation switches the running box inside its container, so only the
units whose configuration changed restart. `deploy .#alpha` deploys the host
and then each box. The adapter relies on deploy-rs' `autoRollback` to set a
box's profile back when its activation fails.

A host deploy that changes the fence loads the new rules into the running
fence. A host deploy that adds a box leaves the running boxes running.

Pods keep their images in the host's system and deploy with it.

## Checks

Every box gets a NixOS VM test, `checks.<system>.box-<service>`. It boots the
box next to the boxes it reaches, and fails when a part the box brings itself
breaks a requirement of the `service-boxes` specification: a unit or container
does not start, a file in the box's layer or data has a foreign owner, a
confined unit leaves its sandbox, a declared port or edge does not connect, or
a LAN port does not answer. With `bulkhead.checks.proxy` set, the test also
runs a box without edges and checks that the proxy refuses it every route. A
flake that sets `bulkhead.checks.enable = false` gets no checks.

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

## License

MIT, see [LICENSE](LICENSE).
