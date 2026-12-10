# Tasks

## 1. The identity

- [x] 1.1 Generate `flake-module/test-only-age-identity.txt` with `age-keygen` and put the TEST ONLY header from design.md above it, and verify `age-keygen -y` reads the file
- [x] 1.2 Add `.gitguardian.yaml` at the repository root with the snippet from design.md, and verify `ggshield secret scan path flake-module/test-only-age-identity.txt` reports no finding and reports one with the file renamed
- [x] 1.3 After the first push, look up the finding in the GitGuardian dashboard if the GitHub app raised one, and resolve it as a test credential

## 2. Generation at build time

- [x] 2.1 Add `bulkhead.checks.generators` with `alnum`, `base64`, `hex` and `passphrase`, each the command agenix-rekey's `age.generators` runs, and leave out `dhparams` and `ssh-ed25519`; verify `nix eval` of the option lists the four names
- [x] 2.2 In `checks.nix`, group the test host's `bulkhead.secrets` by `file` and build one derivation per file that runs the `test` value, the generator or the stub, and pipes it through `age -r`; verify the output of linkding's file decrypts with the identity to 48 alphanumeric characters and the store holds no plaintext copy (`rg` over the derivation's build log and output)
- [x] 2.3 Fail the check's evaluation for a generator with `dependencies` and no `test` value, naming the credential, and verify it with a fixture credential under `just test`

## 3. Decryption in the VM

- [x] 3.1 Add the input `agenix` to `flake.nix` with `inputs.nixpkgs.follows = "nixpkgs"`, and hand its NixOS module from `flake.nix` to the check module
- [x] 3.2 Import agenix, the `bulkhead-agenix-rekey` adapter and inert `rekeyFile` and `generator` declarations on the test host; set each `age.secrets.<name>.file` and `age.identityPaths`; drop the tmpfiles rules for credentials; verify `just box box-check-b` passes with its `witness` unit reading `box-check-token`
- [x] 3.3 Verify `just box box-check-pod` passes with its credential owned by the pod's UID 1000 in its range and mode 0400
- [x] 3.4 Verify the example host still evaluates under `just test` and names no test identity in `age.identityPaths`

## 4. The end-to-end test

- [x] 4.1 Extend linkding's `test.script` with the login as `linkding` with the decrypted password, the refused login with a wrong one, and the length check from design.md, and verify `just box linkding` passes
- [x] 4.2 Replace the paragraph on secrets in `examples/shared-postgres/README.md`: the VM checks generate and decrypt the passwords with a test identity; verify `prose-check` passes

## 5. Documentation

- [x] 5.1 Describe the test identity and its limits in the README's "Checks" section, and verify `prose-check` passes

## 6. Integration

- [x] 6.1 Run `just check` and verify it passes with every `box-*` check

## Workflow follow-up

- Archive `service-tests` first.
- Fleets with generators beyond the four defaults, `dhparams` and `ssh-ed25519` included, set `bulkhead.checks.generators` from a host's `age.generators`.
