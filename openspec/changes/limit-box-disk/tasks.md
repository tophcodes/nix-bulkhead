# Tasks

## 1. Feasibility

- [ ] 1.1 Record the file system and its quota support for each host that imports bulkhead; stop and ask when one of them cannot enforce the bound
- [ ] 1.2 Try a project quota on the root directory of a running NixOS box in a VM; verify that the box's root can neither exceed nor change it

## 2. Bound

- [ ] 2.1 Give a fixture a size with `disk`, let the `fence` check write past it, and verify that the check fails without the bound
- [ ] 2.2 Set the quota before the box starts, for NixOS boxes and pods; verify that `just fence` passes
- [ ] 2.3 Fail evaluation for a file system without support; verify with a fixture host

## 3. Integration

- [ ] 3.1 Move the entry in `docs/security.md` from the gaps to what `size` covers; verify with `prose-check`
- [ ] 3.2 Run `just check` and verify it passes
