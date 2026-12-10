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

- A NixOS box has its full network before its services start, in both
  directions.
- One builder for the links of both kinds of box.
- No packet reaches or leaves a box before the fence has loaded.

**Non-Goals:**

- Taking `CAP_NET_ADMIN` from a NixOS box; see Follow-up.
- IPv6 on box links.
- Moving the data directory setup of a NixOS box out of the container's
  `preStart`.

## Decisions

### The host builds the links, nspawn moves them

nspawn 260 takes `--network-interface=<host name>:<box name>`. It moves the
host's interface into the box's network namespace under the second name
before the box's first process runs, and moves it back under its first name
when the box stops. The option implies a private network namespace, which
nspawn creates in the box's user namespace.

`box-<service>` creates, per link, a veth pair on the host. The host end
gets the host's address and the route to the box, or joins the segment's
bridge. The inside end keeps a temporary name, `vi-<machine>` for the box's
link to the host and `vt-<hash>` for a segment, and carries the MAC the host
derived for it; a MAC survives the move into another namespace. nspawn moves
`vi-<machine>` in as `eth0` and each `vt-<hash>` as `lan<i>`.

The container keeps `privateNetwork = true` and drops `hostAddress`,
`localAddress` and `extraVeths`, so the start script passes no
`--network-veth`, the container init skips its `eth0` setup, and
`postStartScript` finds nothing to do.

### The box sets its addresses before sysinit.target

A move into another network namespace drops an interface's addresses and
routes and sets it down. nspawn configures no address on a moved interface.
A unit in the box, `box-network`, with `DefaultDependencies=no`, ordered
before `sysinit.target` and `network-pre.target`, sets `lo`, `eth0` and each
`lan<i>` up and adds the addresses and routes the pod's builder adds inside
its namespace. Every unit with default dependencies starts after it.

### One builder, one unit name

The pod's network script moves into a function under `config.bulkhead.lib`
that takes the placement, the segments, the host's LAN address and
`lowPorts`. For a pod it returns the commands that build the namespace and
everything in it. For a NixOS box it returns the commands that build the
pairs and the host ends on the host, and the commands `box-network` runs in
the box. Both kinds run the host part in a oneshot `box-<service>`. A pod's
unit keeps its data setup next to it. `container@<machine>` requires it,
starts after it and is `PartOf` it, as a pod's containers are, so rebuilt
links restart the box. A restart of the container alone, such as the exit
status 133 of a reboot inside the box, keeps the links: nspawn moves them
back to the host when the box stops.

Inside a NixOS box the segment links are named `lan<i>`, as in a pod, where
they carried the host's port name `vs-<hash>` before. The fence matches host
names only, and no box declaration names the inside link.

### The fence comes first

`box.nix` already makes the unit that brings a box up require and follow
`box-firewall.service` and the bridge device of each segment. That unit
becomes `box-<service>` for both kinds, so the links, and with them any
packet to or from the box, exist only once the fence has loaded. A failed
load keeps every box down, as before.

### The proxy reaches declared ports only

The host's output chain admits the proxy's user to every box address. A
NixOS box's own firewall shuts the proxy out of undeclared ports; a pod runs
no firewall. The rule names each box with its declared ports:

```
meta skuid <proxy> ip daddr <box> tcp dport { <ports> } accept
```

## Alternatives considered

- **A: the host builds the namespace, nspawn joins it.** bulkhead creates
  `/run/netns/<machine>` on the host and hands it to the container through
  `containers.<machine>.networkNamespace`; the box would lose
  `CAP_NET_ADMIN` over its own network. Rejected: nspawn 260 clones the
  inner child with `CLONE_NEWUSER` and calls `setns` on the network
  namespace afterwards (`src/nspawn/nspawn.c`). The kernel requires
  `CAP_SYS_ADMIN` in the user namespace that owns the network namespace,
  which the box's root lacks, and nspawn fails with "Failed to join network
  namespace: Operation not permitted". Measured in the box check.
- **B: a host unit on the veth device, plus a carrier wait in the box.** A
  unit triggered by `sys-subsystem-net-devices-ve-<machine>.device` brings
  the host end up while the box boots, and a unit in the box waits for
  carrier before `network-online.target`. It needs a `mkForce` over
  nixos-containers' `postStart` and gives a NixOS box a second network path
  next to the pod's.
- **C: retries and `Restart=` per service.** Each service with a boot-time
  network dependency gets its own retry. Every service needs it, and a
  retry that wins the race by luck hides the next one.
- **D: an nftables table per box namespace for the proxy.** The builder
  loads a small table into the box's namespace from the host, which limits
  the proxy to the declared ports. Rejected: the fence stays the one place
  that filters a box's traffic.

## Risks / Trade-offs

- [nspawn dies without cleanup] → When nspawn is killed, the kernel drops
  the box's network namespace with the inside ends, and a veth pair dies
  with either end. The next container start then finds no interface to
  move. Mitigation: the container's `preStart` runs the host part of the
  builder again when `vi-<machine>` is missing.
- [The box changes its own network] → The box's root keeps `CAP_NET_ADMIN`
  in its network namespace and can change its addresses, routes, MACs and
  packet filter, as before this change. The fence drops a foreign source
  address at the host end of the box's link, and the bridge table drops
  foreign MACs and addresses on a segment.
- [`fence-checks` guards the old fields] → Its assertion list names
  `hostAddress`, `localAddress` and `extraVeths`. The change that lands
  second replaces them with the `--network-interface` flags.

## Migration Plan

Update bulkhead and deploy host by host. Every NixOS box restarts once,
since its container unit changes. Rollback: revert the input.

## Follow-up

- **Revisit for defense in depth: a network namespace the host owns.** The
  host would configure the box's addresses through `nsenter` after nspawn
  moved the links, and the box would give up `CAP_NET_ADMIN`, so no process
  in a box could change its own network. nspawn offers no hook between the
  move and the box's first process, so this needs a handshake: the box's
  init waits until the host has configured `eth0`.
- A separate, later change restricts nested user namespaces in NixOS boxes
  and closes the nf_tables path that `CAP_SYS_ADMIN` opens. systemd's
  sandboxing of confined units creates nested user namespaces, so that
  change has to keep confined units working.
