# Spec Delta

## ADDED Requirements

### Requirement: A box runs declared migrations around its processes
A box SHALL run each entry of its `migrations` as a one-shot unit, ordered before the processes it names in `before` and after those it names in `after`. Before each run the unit SHALL run the migration's `check` with the box's data directory as its argument: exit status 0 runs the migration, 1 skips it, and any other status fails the unit. In a pod the check SHALL run on the host as the owner of the box's data, and the migration SHALL run in its own container under the confinement of the pod's containers. In a NixOS box the check and the migration SHALL run inside the box as the box's root. A migration SHALL run again whenever a process it is ordered against restarts. A process in `before` SHALL NOT start while its migration fails.

#### Scenario: A migration is due
- **WHEN** a pod declares a migration before its container `app` whose check exits 0
- **THEN** the migration's container runs to completion before `app` starts

#### Scenario: A migration is not due
- **WHEN** the check of a migration exits 1
- **THEN** the migration's container or script does not run, and the processes in `before` start

#### Scenario: A check breaks
- **WHEN** the check of a migration exits 2
- **THEN** the migration's unit fails and the processes in its `before` do not start

#### Scenario: A migration needs the running service
- **WHEN** a migration names the container `app` in `after`
- **THEN** it runs once `app` counts as started

#### Scenario: The service's image changes
- **WHEN** a deploy restarts the container `app` with a new image and the migration ordered before it is unchanged
- **THEN** the migration's check runs again before `app` starts

#### Scenario: A migration container widens its confinement
- **WHEN** a pod's migration container sets `--network` or a capability
- **THEN** the host's evaluation fails naming the box and the migration
