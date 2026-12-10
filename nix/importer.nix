# Pins what a flake that imports `flakeModules.default` and turns the box
# checks off gets: no stranger box among its services and modules.
{
  inputs,
  lib,
  self,
  ...
}: let
  importer = inputs.flake-parts.lib.mkFlake {inputs = inputs // {self.outPath = ./.;};} {
    imports = [
      inputs.flake-parts.flakeModules.modules
      self.flakeModules.default
    ];
    systems = ["x86_64-linux"];
    bulkhead.checks.enable = false;
  };
  expect = what: actual: wanted:
    lib.assertMsg (actual == wanted) "${what}: got ${builtins.toJSON actual}, want ${builtins.toJSON wanted}";
in {
  perSystem = {pkgs, ...}: {
    checks.importer = assert expect "the modules without checks" (lib.attrNames importer.modules.nixos) ["bulkhead-agenix-rekey" "bulkhead-traefik"];
    assert expect "the services without checks" importer.services {};
    assert expect "the checks without checks" importer.checks.x86_64-linux {};
      pkgs.writeText "importer" "";
  };
}
