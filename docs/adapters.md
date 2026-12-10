# Adapters

bulkhead writes what a reverse proxy and a secret backend need into options of
its own. Two adapters translate those options for common tools. A host imports
either, both or neither; without them the options stay data for a translation
of the fleet's own.

## bulkhead-agenix-rekey

`flake.modules.nixos.bulkhead-agenix-rekey` decrypts every entry of
`bulkhead.secrets` as the agenix secret of the same name, with its generator,
owner and mode. The host imports agenix and agenix-rekey next to it.

## bulkhead-traefik

`flake.modules.nixos.bulkhead-traefik` serves the boxes through Traefik:

- a router and a service per entry of `bulkhead.routes`, under the route's
  name, on `bulkhead.traefik.entryPoints` (default `websecure`) with the
  `tls` block `bulkhead.traefik.tls`;
- per route, the allow list `bulkhead.traefik.allowList` returns, plus the
  addresses of the boxes that reach the route's service through the proxy. A
  list that leaves out the boxes' range admits only those boxes;
- a cross-host entry point per edge from a box on another host: an entry
  point, a router and an allow list for that host's tailnet address;
- further middlewares from `bulkhead.traefik.middlewaresFor`, the hook for a
  fleet's own chains, such as a login in front of a route.

The adapter writes into nixpkgs' `services.traefik` options under stable
names, so a host changes a single router through the module system:

```nix
services.traefik.dynamicConfigOptions.http.routers.linkding.rule =
  lib.mkForce "Host(`links.example.org`) && PathPrefix(`/api/bookmarks/`) && Method(`POST`)";
```
