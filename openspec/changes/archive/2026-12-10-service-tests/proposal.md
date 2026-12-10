# Proposal

## Why

A box check proves the fence: the box boots, its files stay in its IDs, the
proxy reaches its ports, its edges open a TCP connection, and the stranger
gets refused. It does not prove the service works. linkding passed its check
with failed migrations, because the check never asked for linkding's tables
or a page. A service author knows what "works" means for the service and has
no place to say it.

## What Changes

- A service declares `test.script`, a snippet of Python for the NixOS test
  driver. The box check runs it after its isolation subtests, as one more
  subtest, and fails when the snippet raises.
- The snippet receives handles: `box` for the box under test, `boxes` for
  every box the check boots, `host` for the test host, and `as_proxy` for
  commands that run as the proxy's user. A handle runs commands in its box
  and knows the box's address and ports.
- `test.timeout` bounds the snippet, 600 seconds by default.
- **BREAKING**: the existing `test` field moves under the same attribute
  set: `test.box` for the module a NixOS box takes in its check, and
  `test.containers` for the containers that replace a pod's.
- linkding, freshrss and postgres in `examples/shared-postgres` declare
  tests: the app answers through the proxy's user, and the database holds
  the app's tables, owned by the app's database user.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `service-boxes`: new requirements state that a box check runs the
  service's test snippet with handles to the boxes it boots, and that check
  overrides apply in the check only.

## Impact

- `mkBoxedService` and `mkBoxedPod` take `test` as an attribute set; the
  host option `bulkhead.boxes.<name>` carries the rendered snippet and its
  timeout to the check.
- `checks.nix` passes the snippet and the proxy's user to the test script;
  `checks.py` (or `box.py` after `fence-checks`) gains the handle class and
  runs the snippet.
- The test host gains `curl`.
- Importing flakes rename `test = …` to `test.box = …` or
  `test.containers = …`.
- Builds on `box-netns`: the example apps reach their database while they
  boot only after that change.
