# Tasks

## 1. The assertions

- [ ] 1.1 Assert the guarded fields of `containers.<machine>` in the NixOS box module against the values it builds, and verify the example host evaluates and fails once a fixture's `nixos` adds `additionalCapabilities`
- [ ] 1.2 Assert the guarded fields of each final `virtualisation.oci-containers.containers` entry of a pod in place of the check on the specs, and verify `just test` fails once a fixture's `nixos` appends `--security-opt=seccomp=unconfined`
- [ ] 1.3 Assert the commands of `box-firewall` in the host module, and verify `just test` fails once a module overrides its `ExecStart`
- [ ] 1.4 Verify a fixture's `nixos` that binds a host file read-only through `bindMounts` still evaluates

## 2. The shared test host

- [ ] 2.1 Move the test host's node configuration from `testFor` into a function under `config.bulkhead.lib` that takes the boxes to run, and verify `just box box-check-b` passes unchanged
- [ ] 2.2 Split `checks.py` into the helpers, `box.py` and `fence.py`, still run together by the box check, and verify `just box box-check-pod` passes

## 3. The fence check

- [ ] 3.1 Add a repo-local module that defines `checks.<system>.fence` over every fixture and the stranger, running the helpers and `fence.py` once per fixture, and verify `nix build .#checks.x86_64-linux.fence -L` passes
- [ ] 3.2 Add a `just fence` recipe that builds it
- [ ] 3.3 Add a second importer to `checks.importer` with the checks on and no box of its own, and verify it pins an empty `checks.x86_64-linux`, so no `fence` check reaches an importing flake

## 4. The box check

- [ ] 4.1 Drop the mechanism subtests from the box check's script and the credential subtest entirely, and verify `just box box-check-b`, `box-check-pod` and `box-check-hostids` pass
- [ ] 4.2 Declare `box-check-stranger` only with `bulkhead.checks.proxy` set, and verify the second importer of `checks.importer` pins no stranger among its services and modules

## 5. Documentation

- [ ] 5.1 Update the README's "Checks" section and the VM test sentence in `docs/security.md` to the split, and verify `prose-check` passes on both

## 6. Integration

- [ ] 6.1 Run `just check` and verify it passes with the fence check and every `box-*` check

## Workflow follow-up

- `box-egress` puts its internet probe into `fence.py` and adds its scenario to "bulkhead checks its fence on its fixtures"; archive this change first.
- `box-sizes` turns its slice comparison into an assertion, by the same argument.
