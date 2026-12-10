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

- bulkhead builds the network namespace of a NixOS box on the host before
  nspawn starts, with the code that builds a pod's, and hands it to the
  container through `containers.<machine>.networkNamespace`. The box's
  links, addresses, routes and segment MACs are in place when its first
  process runs.
- The NixOS box drops `privateNetwork`, `hostAddress`, `localAddress`,
  `extraVeths` and the `postStart` that sets the segment links up.
- The host's user namespace owns the box's network namespace, so a process
  in the box can no longer change its links, addresses, routes or firewall.
  **BREAKING**: a NixOS box loses `CAP_NET_ADMIN`; its own
  `networking.firewall` is off, and a unit in a box that configures the
  network or binds a port below 1024 fails.
- The host admits the proxy only to a box's declared ports, which the box's
  own firewall did before.
- The unit that builds the namespace requires and follows the fence's unit,
  so no packet reaches a box before the fence holds.
- freshrss gets its VM check back.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `service-boxes`: two new requirements state that a box's network exists
  before the box boots and stays out of the box's control; "A box keeps a
  fixed capability set" drops `CAP_NET_ADMIN`; "Only the proxy and declared
  edges reach a box" limits the proxy to declared ports.

## Impact

- `flake-module/lib/boxed-service.nix`, `boxed-pod.nix`, `box.nix`,
  `capabilities.nix` and `firewall.nix`; a new shared network builder under
  `config.bulkhead.lib`.
- `checks.py` runs its network commands for both kinds of box through
  `ip netns exec`, and a fixture checks the network during boot.
- `docs/security.md` and the README describe the narrower capability set.
- Importing fleets check their NixOS boxes for units that touch the network
  or bind below 1024 before they update.
- `fence-checks` guards the container fields this change replaces; the
  change that lands second updates the other's list.
