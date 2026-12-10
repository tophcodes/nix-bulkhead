# Services that run in a box, by name. Each entry emits
# `flake.services.<name>` and `flake.modules.nixos.<name>`, so the importing
# flake also imports flake-parts' `flakeModules.modules`. The entries stay
# raw: mkBoxedService and mkBoxedPod validate their arguments.
{
  lib,
  config,
  ...
}: let
  inherit (config.bulkhead.lib) mkBoxedService mkBoxedPod;
  build = mk: lib.mapAttrs (name: args: mk (args // {inherit name;}));
  built = build mkBoxedService config.flake.boxes // build mkBoxedPod config.flake.pods;
in {
  options.flake.boxes = lib.mkOption {
    default = {};
    description = "Services that run as a NixOS box, by name: the arguments of mkBoxedService.";
    type = lib.types.lazyAttrsOf lib.types.raw;
  };

  options.flake.pods = lib.mkOption {
    default = {};
    description = "Services that run as a pod of images in a box, by name: the arguments of mkBoxedPod.";
    type = lib.types.lazyAttrsOf lib.types.raw;
  };

  config.flake.services = lib.mapAttrs (_: b: b.service) built;
  config.flake.modules.nixos = lib.mapAttrs (_: b: b.nixos) built;
}
