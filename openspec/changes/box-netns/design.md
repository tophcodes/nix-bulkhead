# Design

## Context

See proposal.md for the motivation. The pinned nixpkgs
(`nixos/modules/virtualisation/nixos-containers.nix`) starts a NixOS box
like this:

1. The start script passes `--network-veth` to nspawn when the container
   has a `hostAddress` or `localAddress`, and `--network-veth-extra` per
   entry of `extraVeths`. nspawn creates both pairs with the box's network
   namespace.
2. nspawn runs with `--notify-ready=yes`, and the unit has `Type=notify`:
   systemd counts the unit as started once the box's own systemd reports
   ready, which it does at the end of its boot.
3. `postStartScript` brings up `ve-<machine>`, adds the host address and the
   route to the box, and attaches each extra veth to its bridge. systemd
   runs it after step 2.
4. bulkhead's own `postStart` sets the MAC and routes of each segment link
   inside the box.

Until step 3 the box's `eth0` is NO-CARRIER. Measured on the example host,
the link comes up about 20 ms after the box reaches multi-user.target.
`After=network-online.target` inside the box does not help, since the box
cannot see the host end. linkding passed its VM check by accident: its
migrations failed, the unit crashed, and the restart ran the setup again
after the link was up. freshrss-config waits for the database and kept the
box from reaching ready until the start timeout (1 minute) killed it.

A pod's unit `box-<service>` creates the namespace `/run/netns/<machine>`,
both ends of the veth pair, the addresses, the routes and each segment link
with its MAC, in a oneshot that every container of the pod requires.

## Goals / Non-Goals

**Goals:**

- A NixOS box has its full network from its first process on, in both
  directions.
- One builder for the network of both kinds of box.
- No packet reaches or leaves a box before the fence has loaded.

**Non-Goals:**

- Closing the nf_tables surface of a NixOS box. A later change restricts
  nested user namespaces in NixOS boxes; see Follow-up.
- IPv6 on box links.
- Moving the data directory setup of a NixOS box out of the container's
  `preStart`.

## Decisions

### The host builds the namespace, nspawn joins it

nixos-containers has `containers.<name>.networkNamespace`, which writes
`NETWORK_NAMESPACE_PATH` into the container's configuration file; the start
script passes it to nspawn as `--network-namespace-path`. The option
excludes `privateNetwork` and `interfaces`. With `privateNetwork = false` and
no addresses, the start script passes neither `--private-network` nor
`--network-veth`, the container init skips its `eth0` setup, and
`postStartScript` finds nothing to do.

A NixOS box sets `networkNamespace = "/run/netns/<machine>"` and drops
`privateNetwork`, `hostAddress`, `localAddress` and `extraVeths`. The unit
that builds the namespace runs before `container@<machine>`.

### One builder, one unit name

The pod's network script moves into a function under `config.bulkhead.lib`
that takes the placement, the segments, the host's LAN address and
`lowPorts`, and returns the commands that build the namespace and the
commands that remove it. It does what the pod's unit does today:

- `ip netns add <machine>`, the veth pair `ve-<machine>` and `eth0`, the
  host address on the host end, the box address in the namespace, the route
  to the box, the default route to the host, `lo` up;
- per segment, the link with its host end `vs-<hash>` on the bridge, its
  inside end `lan<i>` with the derived MAC and the segment address, and the
  routes from `segmentRoutes`;
- `ip_unprivileged_port_start=0` for a pod with `lowPorts`.

Both kinds of box run it in a oneshot `box-<service>`. A pod's unit keeps its
data setup next to it. A NixOS box's unit holds the network alone;
`container@<machine>` requires it, starts after it and is `PartOf` it, as a
pod's containers are, so a rebuilt namespace restarts the box. A restart of
the container alone, such as the exit status 133 of a reboot inside the box,
keeps the namespace.

Inside a NixOS box the segment links are named `lan<i>`, as in a pod, where
they carried the host's port name `vs-<hash>` before. The fence matches host
names only, and no box declaration names the inside link.

Alternative: a separate builder per kind. The segment code has diverged
between the two kinds once already: the NixOS box sets the MAC after the box
runs, the pod before.

### The fence comes first

`box.nix` already makes the unit that brings a box up require and follow
`box-firewall.service` and the bridge device of each segment. That unit
becomes `box-<service>` for both kinds, so the namespace, and with it any
packet to or from the box, exists only once the fence has loaded. A failed
load keeps every box down, as before.

### The box gives up `CAP_NET_ADMIN`

The host's user namespace owns a namespace that `ip netns add` creates on
the host. The kernel checks `CAP_NET_ADMIN`, `CAP_NET_RAW` and
`CAP_NET_BIND_SERVICE` against the user namespace that owns the network
namespace, so the box's root holds none of them there, whatever its bounding
set says. Consequences:

- `keptCapabilities` drops `CAP_NET_ADMIN`, and the box's nspawn flags drop
  it explicitly: `nspawnCapabilities` lists nspawn's default set without it,
  so the difference no longer covers it. The box check reads the bounding
  set as before.
- The box's `networking.firewall` is off. nixos-containers configures no
  addresses for a container without `privateNetwork`; bulkhead sets none
  either. systemd in the box fails to set up loopback with EPERM; the
  builder has brought `lo` up already, and the box check shows whether the
  failure stops a unit.
- A process in a NixOS box binds ports from 1024 up only. bulkhead's
  assertion already requires that for declared ports; a unit that listens
  below 1024 on a port nobody else reaches, such as a local nginx on 80,
  fails to start after the change.
- A unit that writes `net.*` sysctls or calls `ip` in the box fails. The box
  check shows such a unit as failed in the boot.

### The proxy reaches declared ports only

The box's firewall admitted its declared ports, which shut the proxy out of
every other port. The host's output chain admits the proxy's user to every
box address. With the box's firewall off, that rule names each box with its
declared ports:

```
meta skuid <proxy> ip daddr <box> tcp dport { <ports> } accept
```

This also closes undeclared ports of pods, which run no firewall inside.

## Alternatives considered

- **B: a host unit on the veth device, plus a carrier wait in the box.** A
  unit triggered by `sys-subsystem-net-devices-ve-<machine>.device` brings
  the host end up while the box boots, and a unit in the box waits for
  carrier before `network-online.target`. The box keeps `CAP_NET_ADMIN` and
  nspawn's veth. It needs a `mkForce` over nixos-containers' `postStart`
  and gives a NixOS box a second network path next to the pod's.
- **C: retries and `Restart=` per service.** Each service with a boot-time
  network dependency gets its own retry. Every service needs it, and a
  retry that wins the race by luck hides the next one.
- **D: an nftables table per box namespace for the proxy.** The builder
  loads a small table into the box's namespace from the host, which limits
  the proxy to the declared ports. Rejected: the fence stays the one place
  that filters a box's traffic, and the box cannot change it.

## Risks / Trade-offs

- [nf_tables stays reachable] → A NixOS box keeps `CAP_SYS_ADMIN`, which
  lets a process create a nested user namespace. A process in a new user
  namespace holds every capability there, `CAP_NET_ADMIN` included, and can
  create a network namespace with nf_tables in it. Dropping `CAP_NET_ADMIN`
  closes the direct path through the box's own network and leaves this one.
  `docs/security.md` says so and names the follow-up change.
- [A box's unit needs the network capabilities] → It fails after the update.
  Mitigation: the migration plan lists the units to look for.
- [nspawn behaves differently with a foreign namespace] → No NixOS box has
  run with `--private-users` and `--network-namespace-path` together yet.
  The box checks of every NixOS fixture boot that combination before the
  change merges.
- [`fence-checks` guards the old fields] → Its assertion list names
  `privateNetwork`, `hostAddress`, `localAddress` and `extraVeths`. The
  change that lands second replaces them with `networkNamespace`.

## Migration Plan

1. Per host, list the units in NixOS boxes that run `ip`, `nft`,
   `iptables` or `sysctl -w net.*`, or listen below 1024. Move each listener
   to a port from 1024 up, or the service to a pod with `lowPorts`.
2. Update bulkhead and deploy host by host. Every NixOS box restarts once,
   since its container unit changes. Rollback: revert the input.

## Follow-up

- A separate, later change restricts nested user namespaces in NixOS boxes
  and closes the nf_tables path that `CAP_SYS_ADMIN` still opens. systemd's
  sandboxing of confined units creates nested user namespaces, so that
  change has to keep confined units working, and this change leaves it out.
