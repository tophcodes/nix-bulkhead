# Tasks

## 1. Pods

- [x] 1.1 Accept `migrations` in `mkBoxedPod`, build one host unit per migration that runs the check as the data owner and the container with the pod's confinement, and verify `just test` evaluates a fixture pod with a migration
- [x] 1.2 Order the unit against `before` and `after` with `PartOf=`, assert that both lists name containers of the pod and that a migration container does not widen its confinement, and verify a fixture with an unknown name fails evaluation
- [x] 1.3 Give `box-check-pod` a due `before` migration, a skipped one and an `after` migration, and verify `just box box-check-pod` asserts all three outcomes

## 2. NixOS boxes

- [x] 2.1 Accept `migrations` in `mkBoxedService`, build one unit per migration in the box's system with the same check and ordering, and verify `just box box-check-b` asserts a due and a skipped migration

## 3. Integration

- [x] 3.1 Document `migrations` in the doc comments of both helpers and in the README's box list, and verify `prose-check` passes
- [x] 3.2 Run `just check` and verify it passes
