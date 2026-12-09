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

> **Status:** extracted from a private fleet of four NixOS hosts, where it
> runs about 30 services. The commit history up to the extraction is that
> fleet's history of these files. The interface still names a few of the
> fleet's own options and is moving to generic `bulkhead.*` options.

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
- a forged source address and a forged MAC are dropped.

## Specification

[`openspec/specs`](openspec/specs) holds the binding requirements:
`service-boxes` for the runtime and `service-modules` for the declaration.

## License

MIT, see [LICENSE](LICENSE).
