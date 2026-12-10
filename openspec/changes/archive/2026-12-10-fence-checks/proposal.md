# Proposal

## Why

Most subtests of a box's VM check probe bulkhead's own host module: the
nftables fence, the ID map, the capability set and the system call filter.
The box under test has no say in any of them, so a fleet with twenty boxes
runs the same probe of the same rules twenty times, and a failure there
points at bulkhead. The one way a box changes them is its
host module (`nixos`), which is NixOS code on the host and can override what
bulkhead sets; an evaluation-time assertion catches that before a VM boots.

## What Changes

- A host's evaluation fails when a box's host module changes what bulkhead
  sets for that box's container: network, addresses, links, ID range, nspawn
  flags, added capabilities, devices and TUN for a NixOS box; options,
  privilege, capabilities, networks, ports and user for each container of a
  pod; and the unit that loads the fence. A bind mount stays allowed.
- bulkhead's own flake gains `checks.<system>.fence`, a VM test that runs
  every fixture box and the stranger box on one host and probes the fence,
  the ID map, the capability set and the system call filter for each.
- `checks.<system>.box-<service>` keeps only what the box brings itself:
  it boots, its files and processes stay in its IDs, its confined units stay
  confined, its ports and edges connect, its LAN ports answer, and with
  `bulkhead.checks.proxy` its proxy edges pass the gates.
- The subtest that compares a pod credential's owner with the owner the check
  wrote itself goes away.
- An importing flake gets the stranger box only when it sets
  `bulkhead.checks.proxy`, the one box check that still uses it.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `service-boxes`: the requirement "Every box is checked for isolation"
  covers what a box brings itself; new requirements state the fence check on
  bulkhead's fixtures and the evaluation-time guard on a box's host module.

## Impact

- `flake-module/checks.nix` and `checks.py` lose the mechanism subtests; the
  test host they build becomes reusable for the fence check.
- A new repo-local module defines `checks.<system>.fence` over the fixtures.
- The box modules of both kinds and the host module gain assertions.
- Importing flakes run fewer, shorter VM tests and lose `box-check-stranger`
  unless they check the proxy.
- `box-egress` puts its internet probe into the fence check instead of the box
  check, and builds on this change.
- README "Checks" and `docs/security.md` describe the split.
