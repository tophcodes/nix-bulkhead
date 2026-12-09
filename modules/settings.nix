# What the importing flake tells the box runtime about its fleet as a whole.
{lib, ...}: let
  inherit (lib) mkOption types;
in {
  options.bulkhead = {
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
