# Pins what a flake that imports `flakeModules.default` and declares no boxes
# gets, with the box checks off and on: no stranger box among its services and
# modules, and no check.
{
  inputs,
  lib,
  self,
  ...
}: let
  importer = checks:
    inputs.flake-parts.lib.mkFlake {inputs = inputs // {self.outPath = ./.;};} {
      imports = [
        inputs.flake-parts.flakeModules.modules
        self.flakeModules.default
      ];
      systems = ["x86_64-linux"];
      bulkhead.checks.enable = checks;
    };
  expect = what: actual: wanted:
    lib.assertMsg (actual == wanted) "${what}: got ${builtins.toJSON actual}, want ${builtins.toJSON wanted}";
  pins = checks: let
    flake = importer checks;
    with' = "with the checks ${
      if checks
      then "on"
      else "off"
    }";
  in
    expect "the modules ${with'}" (lib.attrNames flake.modules.nixos) ["bulkhead-agenix-rekey" "bulkhead-traefik"]
    && expect "the services ${with'}" flake.services {}
    && expect "the checks ${with'}" flake.checks.x86_64-linux {};
in {
  perSystem = {pkgs, ...}: {
    checks.importer = assert pins false;
    assert pins true;
      pkgs.writeText "importer" "";
  };
}
