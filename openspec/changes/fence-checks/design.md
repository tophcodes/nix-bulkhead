# Design

## Context

A box check boots a test host with the box under test, the boxes it reaches
and a stranger box, and runs `checks.py`. Of its subtests, these read only
state that bulkhead's host module and box wrappers set up: the ID map, the
capability bounding set, the system call filter, the resolver, the refusals
of host ports, of private addresses and of the stranger, the spoof drop and
the refusals on a LAN link. Their inputs from the box are fields of its
declaration (`segments`, `hostIds`, `reaches`), which the fixtures cover.

A box changes that state only through its host module, NixOS code on the host
that can override `containers.<machine>` or a pod's
`virtualisation.oci-containers.containers` entries. Pods already assert their
container options, on the specs `containers` returns, before the host module
merges into them.

One subtest checks nothing: a pod credential's owner is compared with the
owner from `bulkhead.secrets`, and the test host wrote the file with exactly
that owner through its own tmpfiles rule.

## Goals / Non-Goals

**Goals:**

- A box check fails only for something the box brings: its image, its units,
  its data, its ports, its edges.
- bulkhead's mechanism is checked once per change to bulkhead, on fixtures
  that cover every variant of the declaration.
- A box's host module cannot loosen its box without failing evaluation.

**Non-Goals:**

- Guarding against arbitrary host code. A unit that runs `nft flush ruleset`
  stays out of reach of an assertion; the host module is the operator's code,
  and the assertions catch the operator's mistakes.
- Changing what the fence enforces.

## Decisions

### Assertions compare the final value with bulkhead's value

Each box module keeps the value it builds for a guarded field and asserts that
`config` holds the same value after every module merged. Equality catches an
override and an addition through a list merge alike, with no list of flags
that count as widening.

For a NixOS box the guarded fields of `containers.<machine>` are
`privateNetwork`, `privateUsers` and `extraFlags`, which carries the box's
links as `--network-interface` flags, plus `hostAddress`, `localAddress`,
`extraVeths`, `additionalCapabilities`, `allowedDevices` and `enableTun` at
the defaults bulkhead leaves them at. For each container of a pod they are
`extraOptions`, `privileged`, `capabilities`, `networks`, `ports` and `user`,
checked on the final entry in `virtualisation.oci-containers.containers`. The
check on the specs stays: it refuses a container that widens itself in the
box's own declaration, which the comparison takes as bulkhead's value. The host module asserts `ExecStart`, `ExecReload` and `ExecStop` of
`box-firewall`.

`bindMounts` stays open: a host module binds a host file into a box, as the
fleet's `goaccess` binds the proxy's access log, and nixos-containers binds
without an ID map, as `data` is bound. A pod's `volumes` are open in the same
way.

Alternative: run `widens` on the final pod entries and write a NixOS
counterpart. It needs a list of harmless flags per runtime and misses a flag
nobody listed.

### One fence check over all fixtures

A repo-local flake-parts module next to the fixtures defines
`checks.<system>.fence`, so an importing flake never sees it. It boots one host with every
fixture and the stranger, and runs the mechanism subtests for each fixture in
turn. One VM replaces three, and every variant (NixOS box, pod, pod without a
user namespace, routed and unrouted segment) runs in the same boot.

The test host's configuration moves out of `testFor` into a function under
`config.bulkhead.lib` that takes the boxes to run, so the box checks and the
fence check share it.

### Two scripts with shared helpers

`checks.py` splits into a helper part (parameters, `run_in`, `connects`, the
boot loop), `box.py` with the box subtests and `fence.py` with the mechanism
subtests. Each test reads the helpers and its own script into one test script.

The box check keeps: the boot of every present box, the host user of every
process in a box without a user namespace, the owners of the files in the
box's layer and data, the confined units, the proxy reaching every declared
port, every declared edge connecting, the proxy edges with the stranger's 403,
and on each segment the LAN peer and the box reaching each other.

### The stranger comes with the proxy check

Only the proxy subtest of the box check still uses the stranger, for the 403.
That subtest stays per box, because the fleet's own Traefik configuration
(router rules, middlewares, the allow list) decides it. An importing flake
gets `box-check-stranger` only with `bulkhead.checks.proxy` set; this
repository sets it.

### The credential subtest goes

It compares a value with itself. The `witness` unit in `box-check-b` already
shows a NixOS box reads its credential; nothing replaces the pod subtest.

## Risks / Trade-offs

- [A host module legitimately sets a guarded field] → Its evaluation fails
  after the update. A field that turns out to be needed gets an option in the
  box declaration, so bulkhead builds the value and the assertion holds.
- [A fence regression shows only with a fleet's box] → The fence check runs
  only the fixtures. A declaration variant the fixtures miss gets a fixture.
- [`box-sizes` compares the slice's bounds in the box check] → The same
  argument applies: the slice is bulkhead's. That change moves its check to an
  assertion on the slice, as a follow-up outside this change.

## Migration Plan

An importing flake that runs into an assertion moves the override into the
box declaration or drops it. One that relied on `box-check-stranger` without
the proxy check loses it; nothing else reads it.
