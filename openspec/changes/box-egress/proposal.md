# Proposal

## Why

Every box reaches every public address. An attacker in a box downloads tools,
keeps a command channel open and sends data out over it, even from a box
whose service never talks to the internet. Most boxes get their programs and
images from the host's store and answer behind the proxy, so they need no
outgoing connection.

## What Changes

- A service declares `internet`, a boolean, default `false`.
- The host drops new connections from a box without `internet` to public
  addresses, and counts them.
- Everything else a box reaches stays: the host's resolver, the proxy, its
  edges, cross-host entry points and its LAN segments.
- The box check runs a host at a public test address and fails when a box
  without `internet` reaches it, or a box with `internet` does not.
- **BREAKING**: every box loses its outgoing connections to the internet until
  its service declares `internet = true`.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `service-boxes`: the requirement "A box reaches what an internet client
  reaches" admits public addresses only to a box that declares `internet`; the
  box check covers both cases.

## Impact

- The service schema gains `internet`.
- The fence's forward chain gains a drop rule and a counter for boxes without
  `internet`.
- The box check gains a second VM at a public test address.
- Importing fleets set `internet = true` on every service that opens outgoing
  connections before they update.
- DNS stays open: the host's resolver answers every name a box asks for, so a
  box without `internet` can still send data out inside DNS queries.
