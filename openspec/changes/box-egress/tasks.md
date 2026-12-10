# Tasks

## 1. The declaration

- [ ] 1.1 Add `internet` (boolean, default `false`) to the service schema next to `tier`, and verify `nix eval` of a fixture's `flake.services.<name>.internet` returns `false`

## 2. The fence

- [ ] 2.1 Add the set `offline`, the counter `internet` and the drop rule from design.md to the forward chain, and verify the rendered ruleset of a fixture host holds the rule after the private-address drop and before `ip daddr != @addresses accept`
- [ ] 2.2 Update the "The fence" bullet in the README and the "The internet" gap in `docs/security.md`, and verify `prose-check` passes on both

## 3. The check

- [ ] 3.1 Add the node `internet` at `203.0.113.1` with a TCP listener to the box check, and verify the test host routes to it
- [ ] 3.2 Probe it from the box under test and from the stranger box in `checks.py`, expecting a connection exactly when the box declares `internet`, and verify `just box box-check-b` passes and fails once a fixture flips `internet` without the probe's expectation
- [ ] 3.3 Give one fixture `internet = true` so both outcomes run under `just test`, and verify both probes appear in the test log

## 4. Integration

- [ ] 4.1 Run `just check` and verify it passes with every `box-*` check

## Workflow follow-up

- Before deploying into the fleet, find the boxes with outgoing connections per host and declare `internet = true` on their services.
- Archive `box-sizes` and `box-egress` one after the other, carrying the first one's check scenario into the second one's delta.
