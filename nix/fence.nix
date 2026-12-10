# bulkhead's fence check: one NixOS VM test that runs every fixture box and
# the box without edges, `box-check-stranger`, on one host, and probes the ID map, the capability set, the
# system call filter, the fence and the links of each fixture in turn:
#
#     nix build .#checks.x86_64-linux.fence
#
# A box's host module cannot change any of these without failing evaluation,
# so the per-box checks of an importing flake leave them out.
{config, ...}: let
  fixtures = ["box-check-a" "box-check-b" "box-check-hostids" "box-check-pod"];
in {
  perSystem = {
    lib,
    pkgs,
    ...
  }: {
    checks.fence = config.bulkhead.lib.checkTest pkgs {
      name = "fence";
      present = fixtures ++ ["box-check-stranger"];
      script =
        lib.concatMapStrings (n: ''
          box = "${n}"
          ${builtins.readFile ../flake-module/checks/fence.py}
        '')
        fixtures;
    };
  };
}
