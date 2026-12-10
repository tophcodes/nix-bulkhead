# Design

## Context

See proposal.md for the motivation. The fence's forward chain accepts a box's
traffic to cross-host entry points and LAN edges first, then drops new
connections to private addresses outside the boxes' range, then accepts every
other destination outside that range. That last rule is the box's way to the
internet; the host masquerades it under its own address. A box's links on a
LAN segment reach the segment's subnet or the house network only, so a
segment is no way around the host.

## Goals / Non-Goals

**Goals:**

- One switch per service that takes the internet away from its box.
- A counter that shows which boxes tried, so a fleet finds services that need
  the switch on.

**Non-Goals:**

- Destinations by domain. nftables matches addresses, and addresses behind a
  CDN change; an allow list by domain needs a forward proxy that filters by SNI
  or `CONNECT`, a change of its own.
- DNS. The host's resolver keeps answering every name. A resolver that answers
  per box from an allow list is a change of its own.
- IPv6. A box's links carry IPv4 only, and the bridge drops IPv6 on segments.

## Decisions

### A boolean, default off

`internet = false` makes the safe state the one a declaration gets without
thinking, like edges: a box reaches nothing it did not declare.

Alternatives: default `true` keeps fleets running through the update and
leaves every box that never declares the field open. Edge types such as `dns`
or `ntp` add nothing: every box already reaches the host's resolver, and a
container takes its clock from the host.

### A set of addresses and one rule

The fence gains a set `offline` with the addresses of boxes without
`internet`, and one rule after the drop for private addresses:

```
ip saddr @offline ct state new ip daddr != @addresses counter name internet drop
```

The rule sits after the accepts for cross-host entry points and LAN edges, so
both keep working for a box without `internet`. Traffic to the host's resolver
and proxy goes through the input chain and never meets it.

Alternatives: a rule per box on its veth repeats what the set says in one
line, and the counter would need one name per box.

### The fence check uses a second VM

Whether a box reaches the internet depends on the fence rule and the box's
`internet` field, and the box's own content has no say in it. The probe
therefore runs once in the fence check that `fence-checks` introduces, and
no box check carries it. A connection to an address of the test host itself
goes through the input chain and proves nothing about forwarding. The fence
check adds a node `internet` at `203.0.113.1` (TEST-NET-3, outside every
private range the fence knows), on a VLAN shared with the test host, running
a TCP listener. Every fixture dials it, and the check fails unless exactly
the fixtures that declare `internet` connect.

### Builds on `fence-checks`

This change adds its scenario to the requirement "bulkhead checks its fence
on its fixtures", which `fence-checks` introduces, and puts its probe into
that change's fence script. `fence-checks` is archived first. This change no
longer touches "Every box is checked for isolation", so it no longer has to
merge with `box-sizes`.

## Risks / Trade-offs

- [A service needs outgoing connections and declares no `internet`] → It
  fails after the update: update checks, federation, webhooks, mail relays.
  Mitigation: the migration plan finds those services before the update.
- [Exfiltration over DNS] → Stays open; see Non-Goals.
- [A box reaches the internet through an edge] → An edge to a box with
  `internet` or to a proxy route that forwards outward hands the attacker a
  relay. That is a declared path, listed in `docs/security.md` under edges.

## Migration Plan

1. Per host, find the boxes with outgoing connections: `conntrack -L` on the
   host filtered by the box range and a public destination, over a few days.
2. Declare `internet = true` on those services.
3. Update bulkhead and deploy host by host. Rollback: declare `internet =
   true` on the affected service, or revert the input.
