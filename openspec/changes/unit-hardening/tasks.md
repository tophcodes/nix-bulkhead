## 1. Baseline

- [ ] 1.1 Define the baseline from the design's list in bulkhead's library, in the same file as `keptCapabilities` and `refusedSystemCalls`, with a comment that states its precedence
- [ ] 1.2 Apply it at `mkDefault` priority in the confinement hook of a NixOS box, for every unit in `confine`
- [ ] 1.3 Measure the exposure of a confined unit whose module sets no sandbox directive (a plain `systemd.services` unit in a scratch box) and confirm it stays at or below 2.0; tighten the baseline if it does not

## 2. Examples

- [ ] 2.1 linkding: drop every directive the baseline sets; keep `confinement.packages` for the postgres driver
- [ ] 2.2 freshrss: drop every directive the baseline sets; keep `User`, `Group`, `BindPaths`, `UMask = "0007"`, the `SystemCallFilter` exception and each `mkForce` the pool unit's own values still need, with their reasons
- [ ] 2.3 Run `nix build .#checks.x86_64-linux.box-linkding` and `box-freshrss` and confirm both pass
- [ ] 2.4 Run the box checks of the fixtures (`box-check-b`, `box-check-pod`, `box-check-hostids`) and the fence check, and confirm the nginx fixture still starts and scores

## 3. Docs

- [ ] 3.1 README: state under Confinement that a confined unit starts from the hardening baseline and that its module and box override single directives
- [ ] 3.2 `docs/security.md`: describe what the baseline refuses a confined unit
- [ ] 3.3 Run `just check`
