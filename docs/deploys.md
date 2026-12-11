# Deploying boxes

Host and boxes deploy separately: the host's NixOS system does not contain the
boxes' systems. Each NixOS box starts from its own profile,
`/nix/var/nix/profiles/per-container/<machine>/system`, so a change inside one
box deploys only that box and leaves the host's system as it was.
`flake.boxSystems.<host>.<service>` holds the system of each NixOS box a host
in `flake.nixosConfigurations` imports.

`bulkhead.boxSystem` sets what the boxes are evaluated with: `nixpkgs`,
`overlays`, `config`, `timeZone` and `system`, for the fleet and, under
`hosts.<host>`, for one host. A host whose own nixpkgs or time zone differs
fails its evaluation. A box that needs another nixpkgs, overlays or nixpkgs
configuration sets `boxSystem` in its declaration.

Host and box agree on a contract, a hash over what both derive from the box's
declaration: its placement, ports, edges, credentials and data directory. The
host refuses to start a box system built for another contract, and a box
deploy for another contract fails. A change to `reaches` or `ports` therefore
needs a host deploy before the box deploy. A box without a profile is skipped
at boot and starts with its first deploy; a host removes the profiles of boxes
it no longer runs.

With deploy-rs, `config.bulkhead.lib.deployRsProfiles` returns a profile
`box-<service>` per box of a host and their order after the host's system
profile:

```nix
flake.deploy.nodes.alpha = let
  boxes = config.bulkhead.lib.deployRsProfiles {
    host = "alpha";
    deployRs = inputs.deploy-rs.lib.x86_64-linux;
  };
in {
  hostname = "alpha";
  profiles = {system = { /* ... */ };} // boxes.profiles;
  profilesOrder = ["system"] ++ boxes.order;
};
```

`deploy .#alpha.box-linkding` evaluates, builds and activates linkding alone.
The activation switches the running box inside its container, so only the
units whose configuration changed restart. `deploy .#alpha` deploys the host
and then each box. The adapter relies on deploy-rs' `autoRollback` to set a
box's profile back when its activation fails.

A host deploy that changes the fence loads the new rules into the running
fence. A host deploy that adds a box leaves the running boxes running.

Pods keep their images in the host's system and deploy with it.
