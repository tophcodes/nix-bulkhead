# Adapters

bulkhead does not configure a reverse proxy or a secret manager. It collects
routes in `bulkhead.routes` and secrets in `bulkhead.secrets`, and something
else has to turn those into real configuration. The two adapters below do that
for Traefik and agenix. A host can import either, both or neither. Without
them, your flake reads the options and wires them up itself.

## bulkhead-agenix-rekey

Import `flake.modules.nixos.bulkhead-agenix-rekey` together with agenix and
agenix-rekey. It turns every entry of `bulkhead.secrets` into an agenix secret
of the same name, with its generator, owner and mode.

## bulkhead-traefik

Import `flake.modules.nixos.bulkhead-traefik` to serve the boxes through
Traefik. For each entry of `bulkhead.routes` it creates:

- a router and a service with the route's name, on the entry points in
  `bulkhead.traefik.entryPoints` (default `websecure`), with the TLS settings
  from `bulkhead.traefik.tls`;
- an IP allow list: whatever `bulkhead.traefik.allowList` returns for the
  route, plus the boxes that reach the route's service through the proxy. If
  your list leaves out the box range, only those boxes get in;
- any extra middlewares that `bulkhead.traefik.middlewaresFor` returns, for
  example a login in front of a route.

For each box on another host that talks to a service here, it also creates an
entry point, a router and an allow list for that host's tailnet address.

Everything lands in nixpkgs' `services.traefik` options under fixed names, so
you can override a single router like any other NixOS option:

```nix
services.traefik.dynamicConfigOptions.http.routers.linkding.rule =
  lib.mkForce "Host(`links.example.org`) && PathPrefix(`/api/bookmarks/`) && Method(`POST`)";
```
