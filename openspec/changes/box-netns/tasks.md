# Tasks

## 1. The shared network builder

- [ ] 1.1 Move the network part of the pod unit's script and `ExecStop` into a function under `config.bulkhead.lib` that takes the placement, the segments, the host's LAN address and `lowPorts`, and verify `just box box-check-pod` passes unchanged
- [ ] 1.2 Make `box.nix` attach the fence and bridge dependencies to `box-<service>` for both kinds of box, and verify the example host's `box-box-check-b` unit requires and follows `box-firewall.service`

## 2. The NixOS box

- [ ] 2.1 Add the unit `box-<service>` to a NixOS box, running the builder, with `container@<machine>` requiring it, ordered after it and `PartOf` it, and verify in a VM that `/run/netns/<machine>` exists and `eth0` in it is UP with carrier before `container@<machine>` starts
- [ ] 2.2 Set `containers.<machine>.networkNamespace = "/run/netns/<machine>"` and drop `privateNetwork`, `hostAddress`, `localAddress`, `extraVeths` and the segment `postStart`, and verify `just box box-check-b` boots the box with its segment link named `lan0` and its derived MAC
- [ ] 2.3 Turn off `networking.firewall` inside the box, and verify no unit in `box-check-b` fails at boot
- [ ] 2.4 Drop `CAP_NET_ADMIN` from `keptCapabilities`, add it to the box's dropped capabilities explicitly, rewrite the comments in `capabilities.nix` and above the spoof counter in `firewall.nix`, and verify the bounding set subtest of `just box box-check-b` holds no `cap_net_admin`

## 3. The fence

- [ ] 3.1 Replace `meta skuid <proxy> accept` in the output chain with one rule per box that names its declared ports, and verify the proxy user on the test host connects to box-check-a's port 8080 and fails on a second port a unit in the box listens on

## 4. The checks

- [ ] 4.1 Run the network commands of `checks.py` for a NixOS box through `ip netns exec <machine>` as for a pod, including the spoof subtest, which adds the forged address from the host side, and verify `just box box-check-b` passes
- [ ] 4.2 Give `box-check-b` a oneshot unit ordered before `multi-user.target` that connects once, without retry, to its host's resolver, to the proxy and to `box-check-a:8080`, so a box without network at boot fails its check, and verify the check fails with the change to 2.2 reverted
- [ ] 4.3 In the box check, stop a NixOS box's container, start `box-<service>` alone, and assert that the proxy user's connection to the box's port is refused at once (the packet reached the namespace) instead of timing out; verify it with `just box box-check-b`
- [ ] 4.4 Add `freshrss` to `bulkhead.checks.boxes` in `nix/fixtures.nix` and drop the paragraph in `examples/shared-postgres/README.md` that excuses its missing check, and verify `just box freshrss` passes
- [ ] 4.5 If 4.4 fails in the confinement subtest, port the fleet's FreshRSS php-fpm fix (numeric pool user and group IDs, `User=freshrss` on the php-fpm master, nginx in the `freshrss` group) into `examples/shared-postgres/freshrss.nix`, and verify `just box freshrss` passes

## 5. Documentation

- [ ] 5.1 Update the capability bullet in `docs/security.md` and its open point on nf_tables: `CAP_NET_ADMIN` is gone from NixOS boxes, and nf_tables stays reachable through a nested user namespace that `CAP_SYS_ADMIN` allows, until a later change restricts nested user namespaces in NixOS boxes; update the README where it names the capability set; verify `prose-check` passes on both

## 6. Integration

- [ ] 6.1 Run `just check` and verify it passes with every `box-*` check

## Workflow follow-up

- Before deploying into the fleet, list the units in NixOS boxes that run `ip`, `nft`, `iptables` or `sysctl -w net.*`, or listen below 1024.
- Whichever of this change and `fence-checks` lands second replaces `privateNetwork`, `hostAddress`, `localAddress` and `extraVeths` in the guarded fields with `networkNamespace`.
- `service-tests` builds on this change.
- A separate change restricts nested user namespaces in NixOS boxes to close the nf_tables path, and keeps the systemd sandboxing of confined units working.
