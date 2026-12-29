# Proposal

## Why

A confined unit may open IPv4 and IPv6 sockets, whatever it does. A box often also
runs units that only work on files: they render a config, convert data or run a
migration. After a break-in such a unit reaches everything its box reaches.

## What Changes

- An entry of `confine` may state that its unit needs no network. The unit then
  starts in a network namespace of its own without any interface but loopback.
- The box test fails when such a unit reaches the box's own address.
- Units without the statement keep their sockets, so no existing box changes.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `service-boxes`: a confined unit may give up its network.

## Impact

- `confine` accepts an attribute set beside the list of names.
- Boxes adopt it one by one. A migration in a NixOS box is a candidate for a later
  default, once the boxes that use migrations have shown that they need no network.
