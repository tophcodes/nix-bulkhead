# service-boxes

## ADDED Requirements

### Requirement: A size may bound a box's disk
A size in `bulkhead.sizes` SHALL accept `disk`, an upper bound on the space the box's root directory and data directory take together. The host SHALL refuse a write past the bound, and nothing inside the box SHALL be able to raise it. Evaluation SHALL fail when a size sets `disk` and the file system of one of the directories supports no such bound.

#### Scenario: A box writes without end
- **WHEN** a box whose size sets `disk = "2G"` writes a file of 3 GiB into its data directory
- **THEN** the write fails with an error, and another box on the host can still write

#### Scenario: Root in the box
- **WHEN** the box's root tries to change or remove the bound
- **THEN** the host refuses it
