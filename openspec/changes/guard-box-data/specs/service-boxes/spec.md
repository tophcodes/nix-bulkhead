# service-boxes Specification Delta

## ADDED Requirements

### Requirement: A host records the data of its boxes
The first start of a box with `data` on a host SHALL write a marker with a random ID into the data directory, owned by the directory's owner, and a record with that ID and the box's `dataGeneration` into the host's `/var/lib/bulkhead/data-records`, outside every box's data. The host SHALL read and write the marker with the rights of the directory's owner.

#### Scenario: The first start
- **WHEN** a box starts on a host that holds neither a record nor data for it
- **THEN** the data directory contains `bulkhead-marker`, the record holds the same ID, and the box runs

#### Scenario: A box plants a link
- **WHEN** a box replaces its marker with a link to a host file its own user may not write
- **THEN** the host leaves that file unchanged

### Requirement: A box starts only with the data it had
Before every start of a process of a box with `data`, the host SHALL compare the box's record with the marker, after it has tried to mount the filesystems `data` lies on. When the record names the declared generation and the marker is missing or holds another ID, the unit `bulkhead-data-<service>` SHALL end in the state `failed`, its log SHALL name the directory, and no process of the box SHALL start.

#### Scenario: The data is gone
- **WHEN** a box with a record starts and its data directory is empty or missing
- **THEN** `bulkhead-data-<service>` fails and the box does not start

#### Scenario: A mount is missing
- **WHEN** the filesystem that holds a box's data fails to mount and the path is a directory on the root filesystem
- **THEN** `bulkhead-data-<service>` fails and the box does not start

#### Scenario: Another directory is bound
- **WHEN** a box with a record starts and its data directory carries the marker of other data
- **THEN** `bulkhead-data-<service>` fails and the box does not start

#### Scenario: The data is intact
- **WHEN** a box with a record starts and its data directory carries the record's ID
- **THEN** the box runs, and marker and record stay unchanged

#### Scenario: One container of a pod restarts
- **WHEN** a pod's data is gone and one of its containers starts again
- **THEN** that container does not start

### Requirement: bulkhead checks its data guard on its fixtures
bulkhead's own flake SHALL have a NixOS VM test `checks.<system>.data-guard` that fails when a NixOS box, a pod or a pod without a user namespace starts without the data its host recorded, or is refused with it.

#### Scenario: The guard stops comparing
- **WHEN** a change lets a pod start with an emptied data directory
- **THEN** `checks.<system>.data-guard` fails

### Requirement: A box without a record keeps its data
A host without a record for a box SHALL start it with the data directory as it is. It SHALL keep the ID of a marker it finds there, and SHALL otherwise mark the directory. When it marks a directory that holds files, its log SHALL say that it adopts them. The host SHALL write no marker or record for a NixOS box that waits for its first deploy.

#### Scenario: A box from before the records
- **WHEN** a box with files in its data directory, no marker and no record starts
- **THEN** the box runs with those files, and the host writes a marker and a record

#### Scenario: A box moves to another host
- **WHEN** an operator copies a box's data directory to another host and starts the box there for the first time
- **THEN** the box runs, and the new host's record holds the ID of the copied marker

### Requirement: A box declares the generation of its data
A box SHALL take `dataGeneration`, an integer that defaults to 1. When a box starts and its record names another generation, the host SHALL accept the data directory as it is, mark it when it has no marker, and record the declared generation. It SHALL delete and move no data. Evaluation SHALL fail when `dataGeneration` is no integer.

#### Scenario: A deliberate reset
- **WHEN** an operator points `data` at a new directory and raises `dataGeneration`
- **THEN** the box starts with the new, empty directory, and the previous directory stays in place

#### Scenario: A restore without a marker
- **WHEN** an operator restores a snapshot that holds no marker and raises `dataGeneration`
- **THEN** the box starts with the restored files, and the host marks them
