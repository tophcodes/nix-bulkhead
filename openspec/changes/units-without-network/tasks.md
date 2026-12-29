# Tasks

## 1. Statement and check

- [ ] 1.1 Give a fixture a second confined unit that dials its box's address, declare it without network, and verify that the box test fails before the change
- [ ] 1.2 Accept the statement in `confine` and start the unit with `PrivateNetwork=`; verify that `just box box-check-b` passes
- [ ] 1.3 Verify that a unit without network reaches a Unix socket of the same box

## 2. Integration

- [ ] 2.1 Describe the statement in the option and in `docs/security.md`; verify with `prose-check`
- [ ] 2.2 Run `just check` and verify it passes
