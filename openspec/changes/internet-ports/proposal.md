# Proposal

## Why

`internet = true` opens every port of every public address. Most services only
call HTTPS. A box that runs code of a pull request, or a web app after a break-in,
can then send mail from the host's address or scan other networks.

## What Changes

- `internet` also takes a list of ports. The host admits TCP and UDP from the box
  to public addresses on these ports, and drops and counts everything else.
- `true` and `false` keep their meaning, so no existing box changes.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `service-boxes`: a service limits its box's public connections to ports.

## Impact

- The option `internet` changes its type to a boolean or a list of ports.
- The host's rules gain one line per box with a list.
- The `fence` check gains a fixture that lists a port.
