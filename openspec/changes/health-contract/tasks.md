# Tasks

## 1. The declaration

- [x] 1.1 Declare `health` in the service schema with `none` and `endpoints.<port>` (`path`, `status`, `untested`), and verify `just test` evaluates the fixtures
- [x] 1.2 Fail the evaluation of a host whose box declares neither or both, names an unknown port, or runs stand-ins without `untested`, and pin each message in the `examples` check with a fixture that breaks the rule

## 2. The check

- [x] 2.1 Request each endpoint from the proxy's user after the isolation subtests and before `test.script`, and verify `box-box-check-b` and `box-box-check-pod` pass
- [x] 2.2 Print the reason and skip the request for an endpoint with `untested`, and verify `box-box-check-hostids` passes with its reason in the log
- [x] 2.3 Verify `box-box-check-b` fails once its endpoint expects another status code

## 3. The example and the documentation

- [x] 3.1 Declare `health` on linkding, freshrss and postgres in `examples/shared-postgres`, and verify their checks pass
- [x] 3.2 Describe `health` in `docs/checks.md` and in the README's example, and verify every flake check builds
- [x] 3.3 Run `just check` to its end in one pass

## Workflow follow-up

- Declare `health` on every box of an importing fleet in the commit that updates bulkhead.
