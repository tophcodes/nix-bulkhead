# Spec Delta

## ADDED Requirements

### Requirement: A box check runs the service's test
A service SHALL be able to declare `test.script`, Python for the NixOS test driver. The box's check SHALL run it after its isolation subtests, and SHALL fail when it raises or runs longer than the service's `test.timeout`, 600 seconds by default. The snippet SHALL receive a handle for the box under test and for every other box the check boots, each of which runs commands in its box and states its address and ports, the test host, and a way to run a command as the proxy's user.

#### Scenario: A service answers
- **WHEN** linkding's snippet requests its login page from the proxy's user and the page answers with status 200
- **THEN** the snippet passes

#### Scenario: A migration fails
- **WHEN** linkding's snippet asks the postgres box for the owner of linkding's bookmark table and the table does not exist
- **THEN** `checks.x86_64-linux.box-linkding` fails

#### Scenario: A snippet runs too long
- **WHEN** a snippet waits for a unit that never starts
- **THEN** the check fails once the snippet's timeout has passed

#### Scenario: A snippet names a box the check did not boot
- **WHEN** a snippet asks for the handle of a box the check does not run
- **THEN** the check fails naming the box and the boxes it booted

#### Scenario: An importing flake declares a test
- **WHEN** a flake that imports bulkhead declares `test.script` on one of its boxes
- **THEN** its `box-<service>` check runs the snippet

### Requirement: Check overrides apply in the check only
A service SHALL group what its check changes under `test`: `test.box`, a module a NixOS box takes in its check, and `test.containers`, containers that replace a pod's containers of the same name in its check. A host outside the checks SHALL run the box without either.

#### Scenario: A pod needs a test container
- **WHEN** a pod declares `test.containers` with a container `web`
- **THEN** its check runs that `web` in place of the pod's, and every other host runs the pod's own `web`
