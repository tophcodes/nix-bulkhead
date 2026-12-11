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

Host and boxes deploy separately. A change inside one box deploys only that
box, and a host deploy leaves running boxes alone. A change to `reaches` or
`ports` touches both sides, so the host goes first, then the box. `config.bulkhead.lib.deployRsProfiles` returns a
deploy-rs profile per box. [docs/deploys.md](docs/deploys.md) describes the
profiles, the contract and the deploy-rs setup.

## Checks

Every box gets a NixOS VM test, `checks.<system>.box-<service>`. It boots the
box next to the boxes it reaches and fails when the box breaks its isolation:
a unit does not start, a file has a foreign owner, a confined unit leaves its
sandbox, or a declared port or edge does not connect. A service adds its own
test script in `test`. [docs/checks.md](docs/checks.md) describes the script's
interface, the test credentials and the checks bulkhead runs on itself.

## License

MIT, see [LICENSE](LICENSE).
