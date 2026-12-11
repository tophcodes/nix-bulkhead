# What the importing flake tells the box runtime about its fleet as a whole.
{
  inputs,
  lib,
  ...
}: let
  inherit (lib) mkOption types;
  # The fields of a NixOS box's evaluation, each null for "the level below".
  overrides = {
    nixpkgs = mkOption {
      type = types.nullOr types.raw;
      default = null;
      description = "The nixpkgs whose `lib.nixosSystem` evaluates the box.";
    };
    overlays = mkOption {
      type = types.nullOr (types.listOf types.raw);
      default = null;
      description = "The overlays of the box's package set.";
    };
    config = mkOption {
      type = types.nullOr (types.attrsOf types.raw);
      default = null;
      description = "The nixpkgs configuration of the box's package set.";
    };
    timeZone = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "The time zone inside the box.";
    };
    system = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "The platform the box is evaluated for.";
    };
  };
in {
  options.bulkhead = {
    boxSystem = mkOption {
      default = {};
      description = ''
        What a NixOS box is evaluated with, apart from its host. A box takes
        the fleet's values; on a host listed in `hosts`, that host's values
        where they are set; and the `boxSystem` of its own declaration
        (nixpkgs, overlays, config) over both. A host whose own nixpkgs or
        time zone differs from the fleet's and host's values fails its
        evaluation. Overlays cannot be compared, so a box takes them from
        here alone.
      '';
      type = types.submodule {
        options = {
          nixpkgs = mkOption {
            type = types.raw;
            default = inputs.nixpkgs;
            defaultText = lib.literalExpression "inputs.nixpkgs";
            description = "The nixpkgs whose `lib.nixosSystem` evaluates the box.";
          };
          overlays = mkOption {
            type = types.listOf types.raw;
            default = [];
            description = "The overlays of the box's package set.";
          };
          config = mkOption {
            type = types.attrsOf types.raw;
            default = {};
            description = "The nixpkgs configuration of the box's package set, such as `allowUnfree`.";
          };
          timeZone = mkOption {
            type = types.str;
            default = "UTC";
            description = "The time zone inside the box.";
          };
          system = mkOption {
            type = types.str;
            default = "x86_64-linux";
            description = "The platform the box is evaluated for.";
          };
          hosts = mkOption {
            type = types.attrsOf (types.submodule {options = overrides;});
            default = {};
            description = "Values for the boxes of one host, by its `networking.hostName`.";
          };
        };
      };
    };

    houseNetwork = mkOption {
      type = types.str;
      default = "10.0.0.0/8";
      description = ''
        The network a box on a routed LAN segment reaches through the
        segment's `gateway`. Without a gateway a box reaches its segment's
        subnet alone.
      '';
    };

    proxiedRuntimes = mkOption {
      type = types.listOf types.str;
      default = [];
      example = ["nomad"];
      description = ''
        Runtimes beside `box` and `nixos` whose services a box reaches
        through the proxy on its host, at the target's domain. An edge to a
        service of any other runtime fails the evaluation.
      '';
    };

    boxHostModule = mkOption {
      type = types.functionTo types.deferredModule;
      default = _: {};
      defaultText = lib.literalExpression "_: {}";
      example = lib.literalExpression ''
        {name, data}: {
          services.restic.backups.daily.paths = lib.optional (data != null) data;
        }
      '';
      description = ''
        A NixOS module the host imports next to each of its boxes, as a
        function of the box's `name` and `data` directory: what the importing
        fleet keeps per service on a host, such as backups or a placement
        registry.
      '';
    };
  };
}
