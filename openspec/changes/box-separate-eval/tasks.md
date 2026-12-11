# Tasks

## 1. Measure

- [ ] 1.1 Time `nix eval` of the names of the example host's `bulkhead.boxes` with the containers' `config` replaced by `path`, and verify it stays under a second; record the number in design.md, or stop and decide the fallback with Toph if it does not

## 2. Box settings

- [ ] 2.1 Add `bulkhead.boxSystem` (`nixpkgs`, `overlays`, `config`, `timeZone`, `system`) and `bulkhead.boxSystem.hosts.<host>` overrides to `flake-module/settings.nix`, with a resolver `boxSystemFor host`, and verify with `nix eval` that a host override of `system` leaves the other fields at their fleet values
- [ ] 2.2 Add the host assertions on `pkgs.path` and `time.timeZone` against `boxSystemFor`, and verify a fixture host with a different time zone fails evaluation naming host and both values
- [ ] 2.3 Add the service field `boxSystem` (`nixpkgs`, `overlays`, `config`) that overrides the resolved values for one box, and verify a fixture box with its own nixpkgs evaluates with it while its host's assertions pass

## 3. Separate box system

- [ ] 3.1 Move the box's NixOS modules and bulkhead's glue around them out of `containers.<machine>.config` into a function that builds a `nixosSystem` from the service name and `boxSystemFor host`, and verify the example host's boxes evaluate through it
- [ ] 3.2 Write the host's LAN address to `/run/bulkhead/<machine>/host`, bind it read-only into the box, and read it in `box-network`; verify in a box check with a segment that the LAN route exists inside the box
- [ ] 3.3 Export `flake.boxSystems.<host>.<service>` for every host in `flake.nixosConfigurations` and every NixOS box it imports, and verify that changing an option inside one example box changes only that output and leaves the host's toplevel path unchanged
- [ ] 3.4 Set `containers.<machine>.path = "/nix/var/nix/profiles/system"` on production hosts and the box's toplevel store path on the check host, and verify the example host's `/etc/nixos-containers/<machine>.conf` holds the profile path

## 4. Contract

- [ ] 4.1 Add `contractOf name` over placement, ports, resolved edges, pinned domains, credential IDs, data, segments and `user`, and verify with `nix eval` that changing a `box` option keeps it and adding a `reaches` entry changes it
- [ ] 4.2 Publish `/etc/bulkhead/boxes/<service>/{contract,machine}` on the host and `bulkhead-contract` in the box toplevel, and verify both in the example host's and box's build output
- [ ] 4.3 Compare both contracts in `container@<machine>`'s `preStart`, failing with box name and both values, and verify in a box check that a mismatching contract keeps the box from starting
- [ ] 4.4 Add `ConditionPathExists` on the profile to `container@<machine>`, and verify in a VM test that a host without the profile activates and the unit shows as skipped

## 5. Activation and removal

- [ ] 5.1 Write the box activation script (contract check, then reload when active or start when not), and verify in a VM test that a changed environment variable restarts only its unit and a stopped box starts
- [ ] 5.2 Add the host activation step that removes `per-container/<machine>` for boxes in the previous system's `/etc/bulkhead/boxes` and missing from the new one, and verify in a VM test that a removed box's profile goes and a non-bulkhead container's profile and the box's data stay

## 6. deploy-rs adapter

- [ ] 6.1 Add `flake-module/adapters/deploy-rs.nix` with `deployRsProfiles { host; deployRs; }` returning `profiles` and `order`, and verify with `nix eval` against the example host that it lists one `box-<service>` per NixOS box with the per-container profile path
- [ ] 6.2 Verify that evaluating one profile's `path` evaluates only that box's system, by timing it against the host's toplevel evaluation

## 7. Docs and integration

- [ ] 7.1 Update the README (deploying boxes, `bulkhead.boxSystem`, the adapter) and `docs/comparison.md` ("A host change ships as a NixOS deploy"), and verify `prose-check` passes on both
- [ ] 7.2 Run `just check` and verify it passes with every `box-*` check

## Workflow follow-up

- In the infra flake: set `bulkhead.boxSystem` to the values the hosts use today, merge the adapter's profiles into `flake.deploy`, and deploy one host with `deploy .#<host>` before the others.
- Archive `box-sizes` before this change; both modify "Fleet facts reach the runtime through options".
