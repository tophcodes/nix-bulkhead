## Why

A NixOS box is evaluated as part of its host. nixos-containers writes the box's
system store path into the host's `/etc/nixos-containers/<machine>.conf`, so a
change inside one box changes the host's system, and its deploy evaluates the
host with every box on it, at about 0.6 s and 190 MB per box on top of the host
itself. A one-line change to one service costs a full host evaluation, and
deploys the host as a whole.

## What Changes

- The host's container no longer carries the box's system. It starts whatever
  the box's per-container profile holds, so a change inside a box leaves the
  host's system unchanged.
- bulkhead exports each NixOS box's system per host as its own flake output,
  evaluated without the host.
- The package set and time zone of a box come from flake-level bulkhead
  options (`nixpkgs`, `overlays`, `timeZone`, `system`), with an override per
  host. A host whose own nixpkgs or time zone differs from those options fails
  its evaluation.
- Each box carries a contract: a hash of what its host and its system both
  derive from the box's declaration, such as ports, edges, credentials and
  placement. The host records the contract it was built for; a box system
  built for a different contract refuses to activate, and the container
  refuses to start.
- A deploy-rs adapter turns a host's NixOS boxes into deploy-rs profiles, one
  per box, ordered after the host's system profile. `deploy .#<host>.box-<name>`
  evaluates, builds, pushes and activates that one box.
- Activating a box profile reloads a running box through
  `switch-to-configuration test` inside it, so only changed units restart; a
  box that is not running starts.
- A container whose profile does not exist yet is skipped at boot and starts
  with its first box deploy.
- A host removes the profiles of boxes it no longer runs, so their closures
  leave the store at the next garbage collection.
- **BREAKING**: a host deploy alone no longer updates the boxes on it. A fleet
  that deploys with `nixos-rebuild` or another tool than deploy-rs has to
  deploy box profiles itself.
- **BREAKING**: a box no longer inherits overlays and time zone from its
  host's NixOS config; the fleet sets them in the bulkhead options.

Pods stay as they are: their images remain in the host's closure. A separate
change can move them onto the same mechanism.

## Capabilities

### New Capabilities

- `box-deploys`: how a NixOS box's system is built and deployed apart from its
  host: the per-host box outputs, the per-container profile, the contract
  between host and box, activation, first start and removal, and the deploy-rs
  adapter.

### Modified Capabilities

- `service-boxes`: a NixOS box is evaluated with the package set from the
  bulkhead options instead of its host's, and an update of the nixpkgs lock
  reaches a box with its box deploy.
- `service-modules`: the flake-level options through which the runtime reads
  fleet facts gain the package set and time zone of boxes.

## Impact

- `flake-module/lib/boxed-service.nix`: the box's NixOS evaluation moves out of
  `containers.<machine>.config` into a separate evaluation; the host sets
  `containers.<machine>.path` instead.
- `flake-module/settings.nix`: new options for nixpkgs, overlays, time zone and
  system, globally and per host.
- New `flake-module/adapters/deploy-rs.nix`.
- `flake-module/checks.nix`: the box checks have to run the box's separately
  evaluated system, so they keep testing what a deploy ships.
- Importing fleets: the infra flake's `flake.deploy` gains the box profiles
  from the adapter, and moves its overlays and time zone into the bulkhead
  options.
- The in-flight change `box-sizes` also modifies the requirement "Fleet facts
  reach the runtime through options"; this change's delta builds on the
  version `box-sizes` leaves, so `box-sizes` archives first.
