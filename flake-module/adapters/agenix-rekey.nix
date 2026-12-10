# Hands the boxes' secrets to agenix-rekey: a host that imports
# `flake.modules.nixos.bulkhead-agenix-rekey` next to agenix and agenix-rekey
# decrypts every entry of `bulkhead.secrets` as the agenix secret of the same
# name.
{config, ...}: let
  # Bound out here: the NixOS module below shadows `config` with its own.
  inherit (config.bulkhead.lib) hostModule;
in {
  flake.modules.nixos.bulkhead-agenix-rekey = {
    config,
    lib,
    ...
  }: {
    imports = [hostModule];

    bulkhead.secretPath = name: config.age.secrets.${name}.path;

    age.secrets = lib.mapAttrs (_: s:
      {rekeyFile = s.file;}
      // lib.filterAttrs (_: v: v != null) {inherit (s) generator owner group mode;})
    config.bulkhead.secrets;
  };
}
