# The box runtime as functions, under `config.bulkhead.lib`. Each module in
# this directory defines some of them. flake-module/boxes.nix calls mkBoxedService
# and mkBoxedPod for every entry of `flake.boxes` and `flake.pods`; the rest is
# exposed for the importing flake and the checks.
{lib, ...}: {
  options.bulkhead.lib = lib.mkOption {
    type = lib.types.lazyAttrsOf lib.types.raw;
    description = "The box runtime's functions, for the importing flake and the checks.";
  };
}
