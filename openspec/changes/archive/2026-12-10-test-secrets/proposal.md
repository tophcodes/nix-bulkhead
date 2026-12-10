# Proposal

## Why

A box check writes every credential as a plain file with one stub value,
through a tmpfiles rule on the test host. The check never runs the secret
backend's decryption, the owner and mode the adapter sets, or the generator
a credential declares. Two boxes that share a generated password receive
the same stub and agree by construction, so the check cannot show that
they share the secret on a real host.

## What Changes

- bulkhead commits an age identity for its checks only:
  `flake-module/test-only-age-identity.txt`, named and commented as test
  only, with a GitGuardian configuration that marks it as a known test
  secret.
- At build time, one derivation per credential file runs the credential's
  generator (agenix-rekey's `generator.script`, such as `alnum`) and
  encrypts the output to that identity. A credential with a `test` value
  encrypts that value; one without a generator encrypts the stub.
  Credentials that name the same file share one result.
- The test host imports agenix and the `bulkhead-agenix-rekey` adapter;
  agenix decrypts every credential in the VM with the test identity.
- linkding's service test logs in to postgres with the generated password
  from inside the linkding box, and fails with a wrong one.
- The tmpfiles rules that wrote plain credentials go away.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `service-boxes`: new requirements state that the box checks decrypt
  generated, encrypted credentials with the test identity, and that the
  test identity reaches no host outside the checks.

## Impact

- bulkhead's flake gains the input `agenix` (ryantm/agenix) with
  `inputs.nixpkgs.follows`, which the check module receives from
  `flake.nix`. An importing flake can override it through `follows`.
- `checks.nix` gains the generation derivations, the agenix wiring and the
  option `bulkhead.checks.generators`.
- New files: the test identity and `.gitguardian.yaml` at the repository
  root.
- `examples/shared-postgres/linkding.nix` extends its `test.script`.
- Builds on `service-tests`.
