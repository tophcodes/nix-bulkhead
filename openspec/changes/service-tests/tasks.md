# Tasks

## 1. The declaration

- [x] 1.1 Make `test` of `mkBoxedService` an attribute set with `box`, `script` and `timeout`, and of `mkBoxedPod` one with `containers`, `script` and `timeout`; move the fixtures `box-check-b` and `box-check-hostids` to `test.box` and `test.containers`, and verify `just test` passes
- [x] 1.2 Render `test.script` (a string, or a function of `{ pkgs, ports, edges }`) in the box module into `bulkhead.boxes.<name>.test`, with `timeout` defaulting to 600, and verify `nix eval` of the example host's `bulkhead.boxes.box-check-b.test` returns the script and 600

## 2. The check

- [x] 2.1 Pass the snippet as a store file and `bulkhead.proxy.user` from `checks.nix` in `PARAMS`, and add `curl` to the test host
- [x] 2.2 Add the handle class to `checks.py` (or `box.py` once `fence-checks` landed), built on `run_in` and `connects`, with `succeed`, `fail`, `execute`, `wait_until_succeeds`, `wait_for_unit` and `connects`, the `container` argument for pods, and the shared time budget
- [x] 2.3 Run the snippet after the isolation subtests with `exec` of its compiled file, in `with subtest(f"{box} works")`, with `host`, `box`, `boxes`, `as_proxy` and `subtest`, and verify a traceback in the check log names the snippet's file and line
- [x] 2.4 Give `box-check-b` a snippet that reads its nginx page through `as_proxy` and opens its edge to `box-check-a` through `box.connects`, and verify `just box box-check-b` passes and fails once the snippet expects another page body
- [x] 2.5 Give `box-check-pod` a snippet that runs `wget` in its `web` container with `container="web"`, and verify `just box box-check-pod` passes
- [x] 2.6 Verify a snippet that waits on a unit that never starts fails `just box box-check-b` after its `timeout`, and one that asks for `boxes["nobody"]` fails naming the booted boxes

## 3. The example

- [x] 3.1 Declare `test.script` on linkding: the login page answers through `as_proxy`, and `bookmarks_bookmark` belongs to `linkding` on the postgres box; verify `just box linkding` passes
- [x] 3.2 Declare `test.script` on freshrss: its page answers through `as_proxy`, and the postgres box holds a FreshRSS table owned by `freshrss`; look up the table name in the FreshRSS schema; verify `just box freshrss` passes
- [x] 3.3 Declare `test.script` on postgres: `psql` as `postgres` runs `select 1` in the box; verify `just box postgres` passes

## 4. Documentation

- [x] 4.1 Describe `test` in the README's "Checks" section and the wrappers' doc comments, and verify `prose-check` passes on the README

## 5. Integration

- [x] 5.1 Run `just check` and verify it passes with every `box-*` check

## Workflow follow-up

- Archive `box-netns` first; the example's snippets need its network at boot.
- Rename `test` to `test.box` or `test.containers` in importing fleets when they update.
- `test-secrets` builds on this change.
- Add `test.peers`, extra boxes a service's check boots, once a concrete test needs it.
