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
  data = "/var/lib/linkding";
  user = "linkding";
  confine = ["linkding" "linkding-setup" "linkding-background-tasks"];
  # The encrypted database password. The example host decrypts no secrets,
  # so the declaration names /dev/null.
  credentials.db-password = /dev/null;

  box = {
    config,
    ports,
    edges,
    ...
  }: let
    # edges.postgres.postgres is "<address>:<port>" of the postgres box.
    postgres = lib.splitString ":" edges.postgres.postgres;
  in {
    system.stateVersion = "26.05";
    services.linkding = {
      enable = true;
      address = "0.0.0.0";
      port = ports.http;
      database = {
        type = "postgres";
        host = lib.head postgres;
        port = lib.toInt (lib.last postgres);
      };
      environmentFile = config.box.credentialFiles.linkding-env.path;
      settings.LD_CSRF_TRUSTED_ORIGINS = "https://links.example.org";
    };
    # Writes the password into an environment file before the linkding
    # units start.
    box.credentialFiles.linkding-env = {
      for = ["linkding-setup" "linkding" "linkding-background-tasks"];
      env.LD_DB_PASSWORD = "db-password";
    };
  };
};
```

`box` is a plain NixOS module, evaluated inside the container with the host's
package set. Past `box.credentialFiles`, which writes credentials into a file
of the service's own format, the declaration adds no vocabulary on top of
NixOS or podman, so upstream examples apply without translation. A host runs
the service by importing `flake.modules.nixos.linkding`.
[nix/examples.nix](nix/examples.nix) declares `postgres` and `freshrss` next
to it.

## What the host derives from it

- **Placement.** The box's veth addresses (a /30 in `10.250.0.0/16`), its
  machine name and its UID base derive from the service name. Nobody writes a
  number, and the host asserts that no two boxes collide.
- **The fence.** An nftables table of its own admits the proxy and every
  declared edge, drops packets with a forged source at the box's veth, and
  keeps a box away from private addresses past its host. A box reaches
  another host only through a cross-host entry point of that host's proxy,
  which serves one domain to one tailnet address.
- **LAN segments.** A box that discovers peers by multicast joins a VLAN
  bridge as a device of its own. A bridge-family table pins its MAC and IPv4
  address and limits it to its segment.
- **Confinement.** The units named in `confine` run under systemd's
  `confinement`, so each one sees only its own closure.
- **Priority tiers.** `critical`, `normal` and `bulk` map to slices with CPU
  and I/O weights of 1000, 100 and 10 and to OOM score adjustments.
- **Credentials.** Encrypted files are decrypted on the host and handed in
  read-only, as systemd credentials for a NixOS box and as files under
  `/run/secrets` for a pod.

## What the example host gets

`nixosConfigurations.example` runs `linkding`, `freshrss` and the `postgres`
box both reach next to the fixtures of this repository. Each app reaches the
database, neither app reaches the other, and the database reaches neither.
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
no secret backend: it writes what those need into options of its own, and the
importing flake translates them for the tools it runs. An importing flake can
also add fields to `flake.services` and runtimes of its own. The
`service-modules` specification in [`openspec/specs`](openspec/specs) lists
these options and which side sets each.

Two adapters translate those options for common tools:
`bulkhead-traefik` serves the boxes through Traefik, and
`bulkhead-agenix-rekey` decrypts their secrets with agenix.
[docs/adapters.md](docs/adapters.md) describes both.

## Checks

Every box gets a NixOS VM test, `checks.<system>.box-<service>`. It boots the
box next to the boxes it reaches and a stranger box without edges, and fails
when the running box breaks one of the isolation requirements in the
`service-boxes` specification. A flake that sets `bulkhead.checks.enable =
false` gets neither the checks nor the stranger box.

This repository checks its fixtures (`just box box-check-b`) and evaluates a
host that runs all of them (`just test`).

## License

MIT, see [LICENSE](LICENSE).
