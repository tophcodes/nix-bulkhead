# Spec Delta

## ADDED Requirements

### Requirement: Box checks decrypt generated credentials
The test host of a box check SHALL receive every credential of its boxes encrypted to bulkhead's test identity and SHALL decrypt it with agenix through the `bulkhead-agenix-rekey` adapter.

#### Scenario: Two boxes share a generated password
- **WHEN** linkding's check boots linkding and postgres, and both name `linkding-db-password.age` with generator `alnum`
- **THEN** both boxes read one 48-character value, and linkding logs in to postgres with it and fails with any other

#### Scenario: A credential with a test value
- **WHEN** a credential declares `test = "box-check-token"`
- **THEN** the box reads `box-check-token` from the file agenix decrypted

### Requirement: Box checks generate credentials at build time
A box check SHALL produce one value per credential file at build time: the `test` value of a credential that names the file, else the output of the credential's generator, else a fixed stub. The plaintext SHALL NOT reach the store. Evaluation of the check SHALL fail for a credential whose generator reads other secrets and that has no `test` value.

#### Scenario: A generator reads another secret
- **WHEN** a credential's generator declares `dependencies` and the credential has no `test` value
- **THEN** evaluating the box's check fails naming the credential

#### Scenario: The store after a check
- **WHEN** a box check has been built
- **THEN** the store holds each generated value only encrypted

### Requirement: The test identity stays in the checks
bulkhead SHALL keep its test identity in one file whose name and header state it is for the checks only. No module that a host outside the checks imports SHALL name that file. The repository SHALL carry a GitGuardian configuration that excludes the file from secret scans.

#### Scenario: A fleet host
- **WHEN** a host of an importing flake imports bulkhead's box and adapter modules
- **THEN** its configuration holds no reference to the test identity

#### Scenario: A secret scan
- **WHEN** ggshield scans the repository
- **THEN** it reports no finding for the test identity
