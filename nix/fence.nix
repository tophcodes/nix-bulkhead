# bulkhead's fence check: one NixOS VM test that runs every fixture box and
# the box without edges, `box-check-stranger`, on one host, and probes the ID
# map, the capability set, the system call filter, the fence and the links of
# each fixture in turn:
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
      # A host on the internet: an address in TEST-NET-3, outside every
      # private range the fence knows, on the test host's VLAN. It listens
      # on 9999; fence.py routes the test host to it.
      nodes.internet = {
        networking.interfaces.eth1.ipv4.addresses = [
          {
            address = "203.0.113.1";
            prefixLength = 24;
          }
        ];
        networking.firewall.allowedTCPPorts = [9999];
        systemd.services.listener = {
          wantedBy = ["multi-user.target"];
          serviceConfig.ExecStart = "${pkgs.netcat-openbsd}/bin/nc -lk 9999";
        };
      };
      script =
        ''
          internet.wait_for_unit("listener.service")
        ''
        + lib.concatMapStrings (n: ''
          box = "${n}"
          ${builtins.readFile ../flake-module/checks/fence.py}
        '')
        fixtures;
    };
  };
}
