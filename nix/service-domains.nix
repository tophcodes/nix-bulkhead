# Pins `flake.serviceDomains`: a native service on the example host that
# answers under two names, and the evaluation error for a name two services
# claim.
{
  config,
  lib,
  self,
  ...
}: let
  inherit (config.bulkhead.lib) domainsOf;
  expect = what: actual: wanted:
    lib.assertMsg (actual == wanted) "${what}: got ${builtins.toJSON actual}, want ${builtins.toJSON wanted}";
  entry = {
    service = "domain-check";
    hosts.example = {
      lan = "10.77.0.1";
      tailnet = "100.77.0.1";
    };
  };
in {
  flake.services.domain-check = {
    runtime = "nixos";
    hosts = ["example"];
    # box-check-remote reaches it from another host.
    ports.http = 8090;
    domain = {
      name = "d.example.test";
      routes.api = {
        name = "api.example.test";
        path = "/api/";
      };
    };
  };

  perSystem = {pkgs, ...}: {
    checks.service-domains = assert expect "the names of domain-check" (lib.filterAttrs (_: d: d.service == "domain-check") self.serviceDomains) {
      "d.example.test" = entry;
      "api.example.test" = entry;
    };
    assert expect "a name two services claim fails"
    (builtins.tryEval (builtins.deepSeq (domainsOf (config.flake.services
      // {
        domain-twin = {
          runtime = "nixos";
          hosts = [];
          domain = {
            name = "api.example.test";
            routes.default.name = "api.example.test";
          };
        };
      }))
    null))
    .success
    false;
      pkgs.writeText "service-domains" "";
  };
}
