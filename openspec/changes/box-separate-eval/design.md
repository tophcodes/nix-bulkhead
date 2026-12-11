## Context

A NixOS box is a nixos-containers entry whose `config` holds the box's NixOS
modules. nixos-containers sets the container's `path` to
`config.system.build.toplevel` of that nested evaluation and writes it as
`SYSTEM_PATH` into `/etc/nixos-containers/<machine>.conf`, which is part of the
host's system and a restart trigger of `container@<machine>`. The host's store
path therefore depends on every box's store path, and a deploy of any box
evaluates the host and all its boxes.

nixos-containers already supports containers whose system lives outside the
host: the start script binds `/nix/var/nix/profiles/per-container/<machine>`
into the container as `/nix/var/nix/profiles`, and starts
`$SYSTEM_PATH/init` with `/nix/var/nix/profiles/system` as the default.
`ExecReload` of `container@` runs `switch-to-configuration test` inside the
container.

The fleet deploys with deploy-rs. deploy-rs deploys several profiles per node,
each with its own `profilePath` and activation, in `profilesOrder`, and
`deploy .#<node>.<profile>` evaluates only that profile's `path`.

The box system reads these host facts today: the host's `pkgs` (with its
overlays and nixpkgs configuration), `time.timeZone`, `bulkhead.testHost` for
the check override, and `bulkhead.addresses.lan` for the segment routes in
`box-network`.

## Goals / Non-Goals

**Goals:**

- A change inside a NixOS box deploys by evaluating and building that box
  alone.
- A host deploy evaluates no box system.
- A box deploy that would run against a host built for a different
  declaration fails before anything changes.
- The box checks keep testing the system a deploy ships.

**Non-Goals:**

- Pods. Their images stay in the host's closure.
- A deploy tool of bulkhead's own. bulkhead hands deploy-rs what it needs;
  other tools can use the same outputs.
- Deploys of several boxes as one atomic unit.

## Decisions

### The host points the container at the profile path inside the box

The host sets `containers.<machine>.path = "/nix/var/nix/profiles/system"`.
`$SYSTEM_PATH/init` resolves inside the container, where nspawn binds
`per-container/<machine>` as `/nix/var/nix/profiles`, so this string names the
box's profile. The `.conf` and the restart triggers then stay constant across
box changes.

Alternative: `containers.<machine>.flake`. It builds the box on the target
host with `nixos-container update` at first start, from a flake the host has
to fetch. Building on the target is what the fleet avoids.

The host-side check in nixos-containers that reads `$SYSTEM_PATH/system` for
i686 detection then reads the host's own system file. Both are x86_64 or both
aarch64 on every fleet host, so the check gives the right answer; the design
records it because it reads the wrong file.

### Box systems are a flake output per host

`flake.boxSystems.<host>.<service>` is a `nixosSystem` of the box's modules,
the glue bulkhead puts around them today (credentials, confinement,
`box-network`, resolver, firewall ports), and `bulkhead.boxSystem` for that
host. The host list comes from `flake.nixosConfigurations`; a host's boxes
come from the names of its `bulkhead.boxes` filtered by `kind == "nixos"`.

Reading those names evaluates the host's module system up to that one
option, which does not force any container's nested evaluation now that the
host holds none. The first task measures it; if it costs more than a second
per host, the fallback is to read placement from the service's `hosts`, which
would change "Placement follows inclusion" and needs its own decision.

### Package set and time zone come from `bulkhead.boxSystem`

`bulkhead.boxSystem = { nixpkgs; overlays; config; timeZone; system; }` at the
flake level, with `bulkhead.boxSystem.hosts.<host>` overriding any field.
`nixpkgs` defaults to the importing flake's `inputs.nixpkgs`, `timeZone` to
`"UTC"`, `system` to `"x86_64-linux"`.

A host asserts that its `pkgs.path` equals the nixpkgs and its
`time.timeZone` equals the time zone that `bulkhead.boxSystem` resolves for it.
Overlays are functions and cannot be compared; the option's description states
that the boxes take overlays from bulkhead alone.

A box opts out with its own `boxSystem` field in its declaration, which
overrides `nixpkgs`, `overlays` or `config` for that box on every host. Each
field it sets replaces the resolved value; a box that runs the fleet's
overlays plus one of its own lists both in the field. The host assertions compare the host
with the fleet and host values only, so an opted-out box never fails them.
`timeZone` and `system` stay out of the box's field: the time zone follows the
host it runs on, and the platform is the host's.

Without an opt-out a box shares the host's paths for glibc, systemd and the
rest of its base system. An opted-out box brings its own, a few hundred MB per
distinct nixpkgs, and misses a fleet-wide lock update until its own pin moves.

### Host-specific runtime facts reach the box through a bound file

The host writes `/run/bulkhead/<machine>/host` with the facts the box reads
at runtime, today the host's LAN address, and binds it read-only into the box.
`box-network` reads the LAN route from it. The box system then depends on no
host option outside `bulkhead.boxSystem`.

Alternative: add the LAN address to `bulkhead.boxSystem.hosts.<host>`. It
duplicates `bulkhead.addresses.lan` and needs a second consistency assertion.

### The contract is a hash over the shared derivations

The contract hashes, as JSON, the box's placement, declared ports, resolved
`edges`, `pinned` domains, credential IDs, data directory, LAN segments and
`user`. All of these come from flake-level functions (`placementOf`,
`edgesOf`, `fenceOf`, `credentialsOf`) and need no host evaluation. Two of
them read other services' declarations (resolved edges, segments), so a
change in a target service can change a box's contract; the box then needs a
deploy too, which matches what it bakes in.

The host writes it to `/etc/bulkhead/boxes/<service>/contract` next to
`/etc/bulkhead/boxes/<service>/machine`. The box system carries it as
`bulkhead-contract` in its toplevel through `system.systemBuilderCommands`.

### Two checks guard the contract

- The box profile's activation compares its own contract with the host's file
  before it sets the profile, and fails otherwise. deploy-rs then reports the
  failure and leaves the profile.
- `container@<machine>`'s `preStart` compares the host's file with
  `per-container/<machine>/system/bulkhead-contract` and fails the start
  otherwise.

The first stops a box deploy ahead of its host; the second stops a host
deploy from starting a box that no longer matches.

### Activation: profile, then reload or start

The deploy-rs activation for a box: check the contract; deploy-rs sets the
profile; if `container@<machine>` is active, `systemctl reload` it (inside:
`switch-to-configuration test`), otherwise `systemctl start` it. deploy-rs'
magic rollback restores the previous generation and runs the activation again
if the confirmation does not arrive.

### First start and removal

`container@<machine>` gets `ConditionPathExists` on the profile. systemd skips
a unit whose condition fails without marking it failed, so a host activation
with a new box succeeds and the box's first activation starts it.

The host's activation script compares the service directories under
`/run/current-system/etc/bulkhead/boxes` (the previous system, since
`/run/current-system` switches at the end of activation) with the new system's
and removes `per-container/<machine>` for each service that left, reading the
machine name from the old `machine` file. It touches nothing else.

### The deploy-rs adapter

`flake.lib.bulkhead.deployRsProfiles { host; deployRs; }` returns
`{ profiles; order; }`: one profile `box-<service>` per box, using
`deployRs.lib.activate.custom`, and the profile names in a stable order. The
fleet merges `profiles` into its node and appends `order` after `"system"`
in `profilesOrder`.

### Checks build the separate system

The check host sets `path` to the box's separately evaluated toplevel (with
`test.box` applied) as a store path instead of the profile path, and the test
host publishes the same contract file. The VM thereby runs the system a
deploy would ship, and the contract check in `preStart` runs in every box
check.

## Risks / Trade-offs

- [Reading a host's box names may force more of its evaluation than expected]
  → measure first (task 1); fallback named above.
- [Host and box drift on nixpkgs or time zone] → host assertions on both;
  overlays only by documentation.
- [A box deploy and a host deploy race] → deploy-rs runs one node's profiles
  in order; parallel deploys of one host from two machines stay unsupported, as
  today.
- [A stale box after a host deploy that changed its contract stays down until
  its box deploy] → the full node deploy (`deploy .#<host>`) runs the box
  profiles right after the host; a host-only deploy is a deliberate choice.
- [`ConditionPathExists` hides a forgotten first deploy] → the unit shows as
  skipped in `systemctl status`; the adapter's full node deploy covers it.

## Migration Plan

1. Add `bulkhead.boxSystem` to the fleet with the values its hosts use today.
2. Merge the adapter's profiles into `flake.deploy`.
3. `deploy .#<host>` per host. The host switches to profile-based containers,
   whose profiles do not exist yet, so its boxes stop and stay skipped until
   the box profiles in the same run start them, a few seconds later.

Rollback: deploy the previous host generation. Its `.conf` names store paths
again and the profiles are ignored; removing them is optional.

## Open Questions

- Cost of reading a host's box names without the nested evaluation (task 1).
- Whether nspawn accepts the read-only bind of `/run/bulkhead/<machine>/host`
  with `--private-users-ownership=chown`, or the file needs to sit inside the
  box's root.
