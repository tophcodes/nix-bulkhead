# Pins the cross-host entry points: box-check-remote on host `remote` reaches
# two services on the example host, box-check-a and domain-check. Both edges
# share one entry point on the example host's proxy, which serves both
# domains, and the remote host sends the box's connections to the example
# host's port 443 there.
{
  config,
  inputs,
  lib,
  self,
  ...
}: let
  inherit (config.bulkhead.lib) crossHostEntryPointsInto fenceOf;
  expect = what: actual: wanted:
    lib.assertMsg (actual == wanted) "${what}: got ${builtins.toJSON actual}, want ${builtins.toJSON wanted}";
  entryPoints = lib.filter (d: d.source == "box-check-remote") (crossHostEntryPointsInto "example");
  http = self.nixosConfigurations.example.config.services.traefik.dynamicConfigOptions.http;
in {
  flake.services.box-check-remote = {
    runtime = "box";
    hosts = ["remote"];
    ports.http = 8080;
    reaches = map (service: {
      inherit service;
      port = "http";
    }) ["box-check-a" "domain-check"];
  };

  # The host box-check-remote runs on. It has no hardware behind it and is
  # never activated.
  flake.nixosConfigurations.remote = inputs.nixpkgs.lib.nixosSystem {
    modules = [
      self.modules.nixos.bulkhead-traefik
      {
        nixpkgs.hostPlatform = "x86_64-linux";
        system.stateVersion = "26.05";
        boot.loader.systemd-boot.enable = true;
        fileSystems."/" = {
          device = "/dev/disk/by-label/nixos";
          fsType = "ext4";
        };
        networking.hostName = "remote";
        services.traefik.enable = true;
        bulkhead.addresses.tailnet = "100.77.0.2";
      }
    ];
  };

  perSystem = {pkgs, ...}: {
    checks.cross-host-edges = assert expect "the entry points into the example host for box-check-remote" (map (d: removeAttrs d ["port"]) entryPoints) [
      {
        name = "edge-box-check-remote";
        source = "box-check-remote";
        targets = [
          {
            service = "box-check-a";
            domain = "a.box-check.test";
          }
          {
            service = "domain-check";
            domain = "d.example.test";
          }
        ];
        from = "100.77.0.2";
      }
    ];
    assert expect "the DNAT targets of box-check-remote" (map (d: d.address) (fenceOf "box-check-remote").crossHostEntryPoints) ["100.77.0.1"];
    assert expect "the routers of the entry point" (lib.mapAttrs (_: r: {inherit (r) rule service entryPoints;}) (lib.filterAttrs (n: _: lib.hasPrefix "edge-box-check-remote" n) http.routers)) {
      edge-box-check-remote-box-check-a = {
        rule = "Host(`a.box-check.test`)";
        service = "box-check-a";
        entryPoints = ["edge-box-check-remote"];
      };
      edge-box-check-remote-domain-check = {
        rule = "Host(`d.example.test`)";
        service = "domain-check";
        entryPoints = ["edge-box-check-remote"];
      };
    };
      pkgs.writeText "cross-host-edges" "";
  };
}
