# service-modules Specification

## Purpose

A service module is the single declaration of a service in the fleet. The fleet derives placement, Nomad var files, DNS route entries and Cloudflare records from it, while the Nomad job body stays hand-written HCL.

## Requirements

### Requirement: One declaration per service

Every modularised service SHALL be declared exactly once, as a flake-parts module under `modules/services/`, which sets `flake.services.<name>`. The declaration's `runtime` SHALL name the runtime that carries the workload (`nomad`, `nixos`, `box` or `hm`). The runtime names no limit on the config classes the module emits: a `nomad` service still sets NixOS options on the hosts that run it.

#### Scenario: A Nomad service sets host options

- **WHEN** a service with `runtime = "nomad"` needs a host volume
- **THEN** its module sets that volume through the NixOS half it hands to the hosts that import it
- **AND** the service still appears once in `flake.services`

### Requirement: Payload under config/ is never a module

The import root for `modules/services` SHALL exclude every path under a `config/` directory, so job specs, generated var files and other payload are read as data and never imported as Nix modules.

#### Scenario: A job file sits beside a module

- **WHEN** `modules/services/nomad/<name>/config/job.hcl` exists
- **THEN** the flake evaluates without trying to import it as a module

### Requirement: Job bodies stay hand-written HCL

A Nomad service's job spec SHALL be vanilla HCL that a person writes, with `variable` blocks for the values it reads from var files. No generator SHALL render or template the job body. The service schema MUST NOT carry Nomad job vocabulary such as `resources`, `env`, `template` or `task`; a schema that does has become the coupled Nix job DSL that ADR-006 rejected.

#### Scenario: A schema field describes Nomad structure

- **WHEN** a change adds a `flake.services` option that describes a task, a template or resource limits
- **THEN** the change violates this requirement and is rejected in review

#### Scenario: An upstream job example is adopted

- **WHEN** an operator pastes an upstream Nomad job example into `config/job.hcl`
- **THEN** it runs after adding `variable` blocks only, with no translation into Nix

### Requirement: The declaration names its job spec

A Nomad service SHALL name its job spec through `nomad.job`, as a path relative to the declaring module. The fleet SHALL expose every such path, repo-relative, as `flake.serviceJobs.<name>`, and tooling that deploys or validates a service SHALL find the job through that attribute. The generated var file SHALL sit beside the job spec it parameterises.

#### Scenario: A job spec kept in jobs/

- **WHEN** a service declares `nomad.job = ../../../../jobs/s3/job.hcl`
- **THEN** `flake.serviceJobs.s3` is `jobs/s3/job.hcl`
- **AND** its generated var file is `jobs/s3/vars.hcl`

### Requirement: Per-service var file is generated and checked in

`lib/render-service-vars.sh` SHALL render each Nomad service's `vars.hcl` from `flake.serviceVars`. The rendered file SHALL be committed, SHALL NOT be edited by hand, and `lib/render-service-vars.sh --check` SHALL fail in pre-commit when a committed file differs from the module. The renderer SHALL write only files whose content changed.

#### Scenario: A hand edit to vars.hcl

- **WHEN** someone edits a generated `vars.hcl` and commits
- **THEN** the pre-commit check reports DRIFT and the commit fails

#### Scenario: One service changes

- **WHEN** one service's declaration changes and the renderer runs
- **THEN** only that service's `vars.hcl` is rewritten

### Requirement: Derived var-file keys

`flake.serviceVars.<name>` SHALL carry `domain` and `middlewares` when the service declares a domain, `node` when it is placed on exactly one host, `nodes` and `datacenters` when it is placed on at least one host, and every key returned by the service's `vars` function, merged over the derived keys.

#### Scenario: A single-host service

- **WHEN** a service is placed only on host-a and declares `domain.name = "windmill.example.org"`
- **THEN** its var file carries `node = "host-a"`, `nodes = ["host-a"]`, host-a's datacenter and `domain = "windmill.example.org"`

### Requirement: Every var file carries every variable

A service var file SHALL carry every derived and declared variable whether the job uses it or not, and the job SHALL declare the ones it reads. Every validate, plan and run of a modularised job SHALL pass `-hcl2-strict=false`, which relaxes only Nomad's rejection of unused var-file entries.

#### Scenario: A job starts using a derived variable

- **WHEN** a job adds `variable "datacenters"` and references it
- **THEN** it works without any change to the generator

#### Scenario: A typo in the job body

- **WHEN** a modularised job contains an unknown block and is validated with `-hcl2-strict=false`
- **THEN** Nomad still reports the unknown block as an error

### Requirement: Fleet-wide var file

`lib/render-fleet-vars.sh` SHALL render `cluster/vars.hcl` from `flake.fleetVars`: one `global_<name>` key per `flake.global.<name>` and one `<ns>_<name>_by_host` map per host variable `cluster.vars.<ns>.<name>`. The file SHALL be committed, SHALL NOT be edited by hand, and `lib/render-fleet-vars.sh --check` SHALL fail in pre-commit on drift.

#### Scenario: A host declares a backup path

- **WHEN** host-a sets `cluster.vars.backup.paths`
- **THEN** `cluster/vars.hcl` carries `backup_paths_by_host` with a `host-a` entry

#### Scenario: A hand edit to cluster/vars.hcl

- **WHEN** someone edits `cluster/vars.hcl` by hand and commits
- **THEN** the pre-commit check fails

### Requirement: Jobs run with both var files

Every run of a modularised job SHALL pass `-var-file=cluster/vars.hcl` and the service's own `vars.hcl`. `just service-run <name>` SHALL compose that invocation from `flake.serviceJobs`. Service-owned keys stay bare in the service file; only values no service owns go into the fleet-wide file, so the two files never collide on a key.

#### Scenario: Deploying a modularised service

- **WHEN** an operator runs `just service-run windmill`
- **THEN** Nomad receives `cluster/vars.hcl`, the windmill `vars.hcl` and the windmill job spec with `-hcl2-strict=false`

### Requirement: Var files carry no secret values

No secret value SHALL be written into `cluster/vars.hcl` or a service `vars.hcl`. A secret reaches a job only through Nomad Variables, as the secrets capability specifies.

#### Scenario: A job needs a token

- **WHEN** a job needs an API token
- **THEN** the service declares it under `secrets` and the job reads it with `nomadVar`
- **AND** no var file contains the token

### Requirement: Service vars are a function of the fleet view

A service's `vars` option SHALL be a function from a fleet view to an attribute set. The fleet view SHALL offer `global`, `vars.<host>`, `byVar "<ns>.<name>"`, `domainOf "<service>"`, `addresses.<host>` and `datacenterOf "<host>"`, and SHALL offer no route to `serviceVars`, `serviceRoutes`, `serviceSecrets` or raw `nixosConfigurations`. Each value SHALL be a string, number or list a person could type into a var file.

#### Scenario: A service needs another service's domain

- **WHEN** a service's `vars` returns `peer_url = "https://${fleet.domainOf "solid"}"`
- **THEN** its var file carries `peer_url` with solid's declared domain

#### Scenario: A host lacks a host variable

- **WHEN** `fleet.byVar "backup.paths"` is read and host-b declares no `backup.paths`
- **THEN** the result has no `host-b` key

### Requirement: Two sources for non-service values

A fact owned by no single host SHALL be declared as `flake.global.<name>`. A fact a host or one of its aspects owns SHALL be declared on that host as `cluster.vars.<namespace>.<name>`, by the module that knows it. Namespace and name MUST be valid HCL identifiers. Several modules on one host MAY each append to the same list variable.

#### Scenario: Two modules add backup paths on one host

- **WHEN** two service modules imported by host-a each add a path to `cluster.vars.backup.paths`
- **THEN** host-a's value is the concatenation of both lists

### Requirement: Placement follows inclusion

A service whose workload needs something on the host SHALL be placed by the hosts that import its NixOS half: importing it adds the service's name to `cluster.services` on that host. A service that needs nothing on the host SHALL name its placement in `hosts` and be imported by no host. The service's placement SHALL be the union of `hosts` and the hosts listing it in `cluster.services`.

#### Scenario: A host imports a service module

- **WHEN** host-a imports `inputs.self.modules.nixos.windmill`
- **THEN** windmill's var file names host-a as its node without any line naming host-a in the declaration

### Requirement: Registration comes from the helper

`flake.lib.mkNomadService` SHALL add the service's name to `cluster.services` in the NixOS half it returns, so no service module writes that registration by hand. The module SHALL assign `flake.services.<name>` and `flake.modules.nixos.<name>` as literal attribute paths, because option names that depend on `config.flake.lib` cannot be collected.

#### Scenario: A service forgets nothing

- **WHEN** a module builds its service with `mkNomadService { name = "stalwart"; … }`
- **THEN** every host importing the returned NixOS half lists `stalwart` in `cluster.services`

### Requirement: Placement fails loudly on unknown hosts

Evaluation SHALL fail when a service's placement names a host without a `nixosConfiguration`. A host's Nomad datacenter SHALL be read from that host's `cluster.nomad.datacenter`, so the two cannot drift.

#### Scenario: A typo in hosts

- **WHEN** a service declares `hosts = ["frma"]`
- **THEN** evaluation fails naming `frma` as a host with no nixosConfiguration

### Requirement: A routed service resolves to one host

A service that declares a domain SHALL be placed on exactly one host. Evaluation SHALL fail for a routed service placed on zero hosts or on two or more.

#### Scenario: A routed service on two hosts

- **WHEN** a service with `domain.name` set is imported by host-b and host-a
- **THEN** evaluation fails and names both hosts

### Requirement: Audience seeds the derived exposure settings

A service's `domain.audience` (`internal`, `public` or `split`) together with `domain.auth` SHALL default the router middleware chain to `<audience>[-<auth>]@file` and the Cloudflare `proxied` flag to none, `true` or `false` respectively. Each derived setting SHALL be a `lib.mkDefault`, so a service MAY override one field and keep the audience that still describes it.

#### Scenario: An internal service

- **WHEN** a service declares `audience = "internal"` and no `auth`
- **THEN** its middlewares are `["internal@file"]` and it publishes no Cloudflare record

#### Scenario: A public name that is not HTTP

- **WHEN** a public service sets `domain.proxied = false`
- **THEN** its record is unproxied and its audience stays `public`

### Requirement: Route artefacts derive from declarations

`flake.serviceRoutes` SHALL derive one entry per name a routed service answers at, from every service with a domain whatever its runtime. `lib/render-service-dns.sh` SHALL render it into the checked-in CoreDNS route table and Cloudflare record set, and `--check` SHALL fail in pre-commit on drift. A NixOS module SHALL read the rendered file, never `flake.serviceRoutes`.

#### Scenario: A new routed service

- **WHEN** a service declares `domain.name = "feed.example.org"` and the renderer runs
- **THEN** the route table holds `feed.example.org` with its host, without anyone editing CoreDNS config

### Requirement: Rollout reports and deploys nothing

`just rollout <service>` SHALL report, for one Nomad service, whether its var file is current, whether every host it runs on carries the host volumes its job mounts, whether its route-table entry and Cloudflare record match its declaration, and whether the job differs from the running one. It SHALL name the command that fixes each drift, exit non-zero on any drift, and deploy nothing.

#### Scenario: A host lacks a volume

- **WHEN** host-a is missing a host volume the job mounts
- **THEN** the report names the volume and `just deploy host-a`
- **AND** no host or job is deployed

### Requirement: Modularisation is opt-in

Unmodularised jobs under `jobs/<name>/job.hcl` SHALL keep working beside service modules, and no lint SHALL require a module for a job until every job has one. `just jobs-progress` SHALL report how many jobs carry a module. The runner tiers SHALL stay rendered by `packs/gh-runner`, because a Nomad job name cannot be a variable and the tiers differ in job name.

#### Scenario: A job without a module

- **WHEN** `jobs/forgejo/job.hcl` has no service module
- **THEN** `just check-jobs` validates it without var files and no check fails for the missing module

### Requirement: No option both feeds and reads a fleet-derived value

A host's configuration MAY read a value derived across the fleet, such as `flake.scrapeConfigs` or `flake.global`. An option that contributes to a fleet-derived value MUST NOT read any fleet-derived value, or evaluation recurses infinitely.

#### Scenario: The metrics host reads its scrape configuration

- **WHEN** host-b's metrics service reads `inputs.self.scrapeConfigs`, which host-b's own exports feed
- **THEN** evaluation terminates, because the reading option is not one of the registering options

#### Scenario: A registering option reads its aggregate

- **WHEN** a host's `cluster.services` value is computed from `flake.serviceVars`
- **THEN** evaluation fails with infinite recursion and the change is rejected

### Requirement: Every derived value is in the recursion check

Each fleet-derived flake attribute SHALL be added to the evaluation check that forces all of them. The check catches a registering option that reads its own aggregate. It does not catch one that reads a different aggregate, which this requirement forbids all the same.

#### Scenario: A new derived attribute

- **WHEN** a module adds a new fleet-derived flake attribute
- **THEN** the same change adds it to the deep evaluation of derived values
