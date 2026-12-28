# Proposal

## Why

A service's `lan` ports answer at one address in the house network. A laptop on
the tailnet gets the host's tailnet address from the resolver and finds nothing
there, so a protocol the proxy does not carry, such as Git over SSH, works at
home only. No VM test dials a `lan` port either.

## What Changes

- `lan.tailnet = true` makes the host forward the same ports at its tailnet
  address, for connections that arrive on the tailnet interface.
- The host option `bulkhead.tailnetInterface` names that interface
  and defaults to `tailscale0`.
- The box checks and the fence check dial every declared `lan` port from a
  device behind each interface it names and from one behind another interface.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `service-boxes`: `lan` ports can answer on the tailnet, and the checks dial
  them.

## Impact

- A flake without `lan.tailnet` gets the same firewall rules as before.
- The check of a box with `lan` ports now fails when a port does not answer.

## Out of scope

- UDP ports.
- Limiting which tailnet devices may connect; the tailnet's own access rules
  decide that.
