# nix-bulkhead

bulkhead runs each service on a NixOS host in its own container, called a box,
and keeps every box away from the host and from every other box. A VM test per
box checks that this holds.

A box is a NixOS container or a group of podman containers. You write what the
service needs: its ports, the services it talks to, its secrets. bulkhead works
out the rest: addresses, user IDs, firewall rules.

bulkhead runs 37 services on a private fleet of four NixOS hosts.

- [docs/comparison.md](docs/comparison.md): how bulkhead compares to
  docker-compose, Kubernetes, Nomad and the NixOS container modules.
- [docs/security.md](docs/security.md): what a box protects against, and what
  it does not.

## A service

This is most of linkding's declaration:

```nix
flake.boxes.linkding = {
  domain.name = "links.example.org";
  ports.http = 9090;
  # What answers while linkding works. The VM test requests it.
  health.endpoints.http.path = "/health";
  # linkding talks to the `postgres` port of the postgres service.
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

`box` is an ordinary NixOS module. It becomes the container's own NixOS system,
so NixOS options and upstream examples work unchanged. A host runs the service
by importing `flake.modules.nixos.linkding`.
[examples/shared-postgres](examples/shared-postgres/) has the full file, plus
the `postgres` and `freshrss` boxes.

## What bulkhead sets up

- **Addresses and IDs.** Each box gets its own addresses in `10.250.0.0/16`
  and its own range of user IDs, both computed from the service name. You
  never pick a number, and evaluation fails if two boxes would collide.
- **Firewall.** bulkhead writes its own nftables table. A box accepts
  connections only from the reverse proxy and from services that list it in
  `reaches`. It cannot reach the LAN or other hosts, and it reaches the
  internet only with `internet = true`, or on the ports it lists there. Packets with a faked source address get
  dropped.
- **Other hosts.** A box reaches a service on another host only through that
  host's reverse proxy, over the tailnet.
- **LAN segments.** A box that needs multicast discovery joins a VLAN as its
  own device. The host pins its MAC and IP address and keeps it inside that
  VLAN.
- **Sandboxed units.** Units listed in `confine` see only their own files and
  start with a strict set of systemd sandbox settings. The service can loosen
  single settings.
- **CPU, memory, processes.** `tier` (`critical`, `normal`, `bulk`) sets CPU
  and I/O weight and OOM priority. `size` (`sm`, `md`, `lg`, `xl`, or one the
  host defines) caps memory and process count. The default is `md`.
- **Secrets.** The host decrypts them and hands each box its own, read-only.
- **Lost data.** A box that had data on its host refuses to start once that data
  is gone, and leaves a failed unit. An unmounted disk or a broken restore
  therefore stops the service before it can start empty. See
  [docs/deploys.md](docs/deploys.md#data-that-is-gone).
- **Migrations.** `migrations` declares one-shot steps that run before or after
  a box's processes, such as a data conversion between major versions. A bash
  check decides on every start of those processes whether a step runs. In a
  pod, the step runs in its own container under the pod's confinement.

## Using it in your flake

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

bulkhead brings no reverse proxy and no secret manager. It writes routes and
secrets into its own options, and your flake hands them to whatever you run.
Two adapters cover the usual case: `bulkhead-traefik` for Traefik and
`bulkhead-agenix-rekey` for agenix. See [docs/adapters.md](docs/adapters.md).
The `service-modules` spec in [`openspec/specs`](openspec/specs) lists every
option.

## Deploying

The host and its boxes deploy separately. Changing one box deploys only that
box, and deploying the host leaves running boxes alone. Changing `reaches` or
`ports` affects both, so deploy the host first, then the box. With deploy-rs,
`config.bulkhead.lib.deployRsProfiles` gives you one profile per box. See
[docs/deploys.md](docs/deploys.md).

## Checks

Every box gets a VM test, `checks.<system>.box-<service>`. It boots the box
with the boxes it talks to and fails if a unit does not start, a file has the
wrong owner, a sandboxed unit escapes, or a declared connection does not work.
A service can add its own test script. See [docs/checks.md](docs/checks.md).

## License

MIT, see [LICENSE](LICENSE).
