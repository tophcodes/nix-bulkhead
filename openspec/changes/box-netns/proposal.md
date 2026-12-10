# Proposal

## Why

A NixOS box has no network while it boots. nixos-containers lets nspawn
create the veth pair and brings up the host end, its address and its route
in the unit's `postStart`, which systemd runs once the box reports ready,
after the box's boot has finished. Until then the box's `eth0` has no
carrier: its edges, the proxy, the host's resolver, the internet and its LAN
segment links are out of reach, in both directions. A unit that waits for
the network during boot holds the box until the start timeout of 1 minute
kills it, as freshrss-config did. A pod does not have the problem: its unit
builds the network namespace and both ends of every link before any
container starts.

## What Changes

- bulkhead builds the links of a NixOS box on the host before nspawn starts,
  with the code that builds a pod's network: one veth pair per link, the
  host end with its address and route or on its segment's bridge, the inside
  end under a temporary name with the MAC the host derived for it.
- nspawn moves each inside end into the box's network namespace with
  `--network-interface`, as `eth0` or `lan<i>`, before the box's first
  process runs. The host end has carrier from then on.
- A unit in the box sets its addresses and routes before `sysinit.target`,
  so every service of the box starts with its network in place.
- The NixOS box drops `hostAddress`, `localAddress`, `extraVeths` and the
  `postStart` that sets the segment links up. It keeps `privateNetwork`,
  `CAP_NET_ADMIN` and its own firewall.
- The host admits the proxy only to a box's declared ports. A NixOS box's
  own firewall did that for NixOS boxes; pods had no such limit.
- The unit that builds the links requires and follows the fence's unit, so
  no packet reaches a box before the fence holds.
- freshrss gets its VM check back.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `service-boxes`: a new requirement states that a box's network exists
  before the box's services start; "Only the proxy and declared edges reach
  a box" limits the proxy to declared ports.

## Impact

- `flake-module/lib/boxed-service.nix`, `boxed-pod.nix`, `box.nix`,
  `edges.nix` and `firewall.nix`; a new shared network builder under
  `config.bulkhead.lib`.
- `checks.py` names a NixOS box's segment links `lan<i>`, as a pod's, and a
  fixture checks the network during boot.
- Every NixOS box restarts once on update, since its container unit changes.
- `fence-checks` guards the container fields this change replaces; the
  change that lands second updates the other's list.
