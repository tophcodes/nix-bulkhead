# Tasks

## 1. The shared network builder

- [x] 1.1 Move the network part of the pod unit's script and `ExecStop` into a function under `config.bulkhead.lib` that takes the placement, the segments, the host's LAN address and `lowPorts`, and verify `just box box-check-pod` passes unchanged
- [x] 1.2 Make `box.nix` attach the fence and bridge dependencies to `box-<service>` for both kinds of box, and verify the example host's `box-box-check-b` unit requires and follows `box-firewall.service`

## 2. The NixOS box

- [x] 2.1 Give the builder the host part for a NixOS box (the pairs, the host ends, the inside ends as `vi-<machine>` and `vt-<hash>` with their MACs) and add the unit `box-<service>` running it, with `container@<machine>` requiring it, ordered after it and `PartOf` it, and verify in a VM that `ve-<machine>` is UP and `vi-<machine>` exists before `container@<machine>` starts
- [x] 2.2 Pass `--network-interface=vi-<machine>:eth0` and `--network-interface=vt-<hash>:lan<i>` to nspawn and drop `hostAddress`, `localAddress`, `extraVeths` and the segment `postStart`, and verify `just box box-check-b` boots the box with its segment link named `lan0` and its derived MAC
- [x] 2.3 Add the unit `box-network` in the box, with `DefaultDependencies=no` and ordered before `sysinit.target` and `network-pre.target`, that sets the links up and adds the addresses and routes, and verify no unit in `box-check-b` fails at boot
- [x] 2.4 Make the container's `preStart` run the host part again when `vi-<machine>` is missing, and verify in the box check that the box boots again after its nspawn process is killed with SIGKILL

## 3. The fence

- [x] 3.1 Replace `meta skuid <proxy> accept` in the output chain with one rule per box that names its declared ports, and verify the proxy user on the test host connects to a box's declared port and fails on a second port a process in the box listens on

## 4. The checks

- [x] 4.1 Name a NixOS box's segment link `lan<i>` in `checks.py`, as a pod's, and verify `just box box-check-b` passes
- [x] 4.2 Give `box-check-b` a oneshot unit ordered before `multi-user.target` that connects once, without retry, to its host's resolver, to the proxy and to `box-check-a:8080`, so a box without network at boot fails its check, and verify the check fails with the change to 2.2 reverted
- [x] 4.3 Add `freshrss` to `bulkhead.checks.boxes` in `nix/fixtures.nix` and drop the paragraph in `examples/shared-postgres/README.md` that excuses its missing check, and verify `just box freshrss` passes
- [x] 4.4 If 4.3 fails in the confinement subtest, port the fleet's FreshRSS php-fpm fix (numeric pool user and group IDs, `User=freshrss` on the php-fpm master, nginx in the `freshrss` group) into `examples/shared-postgres/freshrss.nix`, and verify `just box freshrss` passes

## 5. Integration

- [x] 5.1 Run `just check` and verify it passes with every `box-*` check

## Workflow follow-up

- Whichever of this change and `fence-checks` lands second replaces `hostAddress`, `localAddress` and `extraVeths` in the guarded fields with the `--network-interface` flags.
- `service-tests` builds on this change.
- Revisit for defense in depth: a network namespace the host owns, with `CAP_NET_ADMIN` gone from NixOS boxes (design.md, Follow-up).
- A separate change restricts nested user namespaces in NixOS boxes to close the nf_tables path, and keeps the systemd sandboxing of confined units working.
