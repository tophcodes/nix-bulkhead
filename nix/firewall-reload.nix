# A switch that adds a box changes the fence. The test host runs
# box-check-a, switches to a configuration that adds box-check-stranger, and
# checks that box-check-a kept running and the fence admits the new box:
#
#     nix build .#checks.x86_64-linux.firewall-reload
#
# Every box unit requires box-firewall.service, so a restart of the fence
# would restart every box on the host.
{config, ...}: let
  inherit (config.bulkhead.lib) checkHost placementOf;
  hostModulesOf = config.flake.modules.nixos;
  running = "box-check-a";
  added = "box-check-stranger";
in {
  perSystem = {
    lib,
    pkgs,
    ...
  }: {
    checks.firewall-reload = pkgs.testers.runNixOSTest {
      name = "firewall-reload";
      nodes.host = {
        imports = [(checkHost [running])];
        specialisation.added.configuration.imports = [hostModulesOf.${added}];
        # It fails on the test host's read-only store image whenever a
        # switch starts it, which fails the switch.
        systemd.services.register-nix-paths.enable = lib.mkForce false;
      };
      testScript = let
        inherit ((placementOf running)) machine;
        address = (placementOf added).localAddress;
      in ''
        units = ["box-firewall.service", "box-${running}.service", "container@${machine}.service"]

        def invocations():
            return {u: host.succeed(f"systemctl show -p InvocationID --value {u}").strip() for u in units}

        host.wait_for_unit("container@${machine}.service")
        before = invocations()
        host.succeed("/run/current-system/specialisation/added/bin/switch-to-configuration test")
        after = invocations()
        assert before == after, f"the switch restarted units:\n{before}\n{after}"
        host.succeed("nft list set inet boxes addresses | grep -F ${address}")
      '';
    };
  };
}
