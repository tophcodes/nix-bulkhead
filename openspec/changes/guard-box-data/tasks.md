# Tasks

## 1. Test

- [x] 1.1 Add the VM test `checks.<system>.data-guard` for a NixOS box, a pod and a pod without a user namespace, and verify it fails on the missing marker

## 2. Guard

- [x] 2.1 Add the guard script and the unit `bulkhead-data-<service>`, move the creation of the data directory into the unit, and verify a refused start leaves the unit failed
- [x] 2.2 Require the unit from the container of a NixOS box and from the network unit, containers and migrations of a pod, and verify `data-guard` passes
- [x] 2.3 Accept `dataGeneration` in `mkBoxedService` and `mkBoxedPod`, reject a value that is no integer, and verify the test's fixture of generation 2 records it
- [x] 2.4 Cover a data directory on a `nofail` mount that fails, and verify the guard reports it

## 3. Integration

- [x] 3.1 Document the guard, resets, restores and moves in `docs/deploys.md` and the README, and verify `prose-check` passes
- [x] 3.2 Run `just check` and verify it passes
