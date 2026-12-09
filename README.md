# nix-bulkhead

A [flake-parts](https://flake.parts) module that runs every service of a NixOS
host in a box of its own, and checks that the box stays shut.

A box is a NixOS container when nixpkgs packages the application, and a set
of podman containers from upstream images when it does not. Either way the
service gets an address of its own, a fixed range of 65536 user IDs, a
capability set no wider than podman's default, podman's system call filter,
and its own data directory. The host admits connections to a box from its
reverse proxy and from services that declare an edge to it, and drops the
rest.

bulkhead comes from a private fleet of four NixOS hosts, where it runs 37
services. The commit history before the extraction is that fleet's history
of these files; the fleet now imports this flake.

![How a declaration becomes a box, and where the importing flake takes over](docs/architecture.svg)

## What a service declares

```nix
flake.boxes.notes = {
  domain.name = "notes.example.org";
  ports.http = 8080;
  # notes opens connections to the search service's `http` port.
  reaches = [{service = "search"; port = "http";}];
  data = "/var/lib/notes";
  apps = ["nginx"];

  box = {ports, edges, ...}: {
    system.stateVersion = "26.05";
    services.nginx = {
      enable = true;
      virtualHosts.default = {
        listen = [{addr = "0.0.0.0"; port = ports.http;}];
        root = "/var/lib/notes/site";
        # edges.search.http is "<address>:<port>" of the search box.
        locations."/search/".proxyPass = "http://${edges.search.http}";
      };
    };
  };
};
```

`box` is a plain NixOS module, evaluated inside the container with the host's
package set. The declaration adds no vocabulary on top of NixOS or podman, so
upstream examples apply without translation. A host runs the service by
importing `flake.modules.nixos.notes`.

## What the host derives from it

- **Placement.** The box's veth addresses (a /30 in `10.250.0.0/16`), its
  machine name and its UID base derive from the service name. Nobody writes a
  number, and the host asserts that no two boxes collide.
- **The fence.** An nftables table of its own admits the proxy and every
  declared edge, drops packets with a forged source at the box's veth, and
  keeps a box away from private addresses past its host. A box reaches
  another host only through a door of that host's proxy, which serves one
  domain to one tailnet address.
- **LAN segments.** A box that discovers peers by multicast joins a VLAN
  bridge as a device of its own. A bridge-family table pins its MAC and IPv4
  address and limits it to its segment.
- **Confinement.** The units named in `apps` run under systemd's
  `confinement`, so each one sees only its own closure.
- **Priority tiers.** `critical`, `normal` and `bulk` map to slices with CPU
  and I/O weights of 1000, 100 and 10 and to OOM score adjustments.
- **Credentials.** Encrypted files are decrypted on the host and handed in
  read-only, as systemd credentials for a NixOS box and as files under
  `/run/secrets` for a pod.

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

bulkhead runs the boxes and their fence. It configures neither a reverse
proxy nor a secret backend: it writes what they need into options of its
own, and the importing flake translates those for the tools it runs.

| Option | Level | Set by | Carries |
|---|---|---|---|
| `bulkhead.proxiedRuntimes` | flake | importer | runtimes besides `box` and `nixos` that a box reaches through the proxy |
| `bulkhead.houseNetwork` | flake | importer | the network a routed LAN segment leads to (default `10.0.0.0/8`) |
| `bulkhead.boxHostModule` | flake | importer | a NixOS module per box, for backups and the like |
| `bulkhead.checks.hostModules` | flake | importer | stubs the VM test host needs for the importer's own options |
| `bulkhead.addresses.{tailnet,lan}` | host | importer | this host's addresses, for doors between hosts and LAN routes |
| `bulkhead.proxy.user` | host | importer | the proxy's user, which the fence admits |
| `bulkhead.nativeServices` | host | importer | native services whose edges to boxes the fence admits |
| `bulkhead.secretPath` | host | importer | where the secret backend decrypts a secret |
| `bulkhead.routes` | host | bulkhead | routers the proxy keeps for the boxes |
| `bulkhead.gates` | host | bulkhead | box addresses the proxy admits to a service |
| `bulkhead.secrets` | host | bulkhead | encrypted files the backend decrypts for the boxes |

The schema of `flake.services` is open: the importing flake declares the
option again to add fields such as DNS records or a login in front of a
route, and extends `runtime` with runtimes of its own. The module system
merges both declarations.

## Adapters

Two adapters translate those options for common tools. A host imports
either, both or neither; without them the options stay data for a
translation of the fleet's own.

**`flake.modules.nixos.bulkhead-agenix-rekey`** decrypts every entry of
`bulkhead.secrets` as the agenix secret of the same name, with its generator,
owner and mode. The host imports agenix and agenix-rekey next to it.

**`flake.modules.nixos.bulkhead-traefik`** serves the boxes through Traefik:

- a router and a service per entry of `bulkhead.routes`, under the route's
  name, on `bulkhead.traefik.entryPoints` (default `websecure`) with the
  `tls` block `bulkhead.traefik.tls`;
- the allow list `bulkhead.traefik.allowList` returns for a route, widened by
  the route's gates: a list without the boxes' range admits exactly the boxes
  that declare an edge;
- a door per edge from a box on another host: an entry point, a router and an
  allow list for that host's tailnet address;
- further middlewares from `bulkhead.traefik.middlewaresFor`, the hook for a
  fleet's own chains, such as a login in front of a route.

The adapter writes into nixpkgs' `services.traefik` options under stable
names, so a host changes a single router through the module system:

```nix
services.traefik.dynamicConfigOptions.http.routers.notes-api.rule =
  lib.mkForce "Host(`notes.example.org`) && Path(`/api/v1/upload`) && Method(`POST`)";
```

## Checks

Every box gets a NixOS VM test, `checks.<system>.box-<service>`. It boots the
box next to the boxes it reaches and a stranger box without edges, then
verifies on the running system:

- the box's root maps to an unprivileged host ID, and every file it owns
  lies in its range;
- its capability bounding set stays inside the allowed set;
- every refused system call answers `EPERM`;
- each confined unit runs in its own mount namespace and scores at most 2.0
  in `systemd-analyze security`;
- the proxy and the declared edges connect, while host root and the stranger
  do not;
- a forged source address and a forged MAC are dropped;
- with `bulkhead.checks.proxy`, an edge through the proxy reaches its target
  at its domain through the Traefik adapter, and the stranger gets a 403.

This repository checks two fixtures, a NixOS box and a pod, each with data,
an edge and a LAN segment (`just box box-check-b`), and evaluates a host that
runs all of them (`just test`).

## Specification

[`openspec/specs`](openspec/specs) holds the binding requirements:
`service-boxes` for the runtime and `service-modules` for the declaration.

## License

MIT, see [LICENSE](LICENSE).
