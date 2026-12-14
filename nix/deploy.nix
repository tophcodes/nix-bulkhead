# bulkhead's deploy checks, for a box that starts from its per-container
# profile as on a fleet host:
#
#     nix build .#checks.x86_64-linux.deploy
#     nix build .#checks.x86_64-linux.stale-profiles
#
# `deploy` boots a host whose box has no profile yet, then deploys three
# systems of box-check-b the way the deploy-rs adapter does: the first, one
# that changes a single unit, and one built for another contract.
# `stale-profiles` runs the removal of the profiles of boxes a host left.
{config, ...}: let
  lib' = config.bulkhead.lib;
  name = "box-check-b";
  fixture = config.flake.boxes.${name};
  # Without network-at-boot, which needs box-check-a; a failed unit fails
  # every switch inside the box.
  args =
    fixture
    // {
      inherit name;
      box = {lib, ...}: {
        imports = [fixture.box];
        systemd.services.network-at-boot.enable = lib.mkForce false;
      };
    };
  inherit (lib'.placementOf name) machine;
  # The test host is named `host`, after its node. `test` adds the fixture's
  # test module, which its credential's test value needs.
  systemOf = changes:
    ((lib'.mkBoxedService (args // changes)).systemFor {
      host = "host";
      test = true;
    }).config.system.build.toplevel;
in {
  perSystem = {
    lib,
    pkgs,
    ...
  }: let
    # What deploy-rs' activate.custom puts in a profile: the system and the
    # activation at deploy-rs-activate.
    activatable = system:
      pkgs.runCommand "box-deploy-${baseNameOf system}" {} ''
        mkdir $out
        ln -s ${system}/* $out/
        install -m 755 ${pkgs.writeShellScript "deploy-rs-activate" (lib'.boxActivation name)} $out/deploy-rs-activate
      '';
    first = activatable (systemOf {});
    changed = activatable (systemOf {
      box = {
        imports = [args.box];
        systemd.services.nginx.environment.BULKHEAD_DEPLOY = "changed";
      };
    });
    # A different data directory is part of the contract.
    stale = activatable (systemOf {data = "/var/lib/box-check-stale";});
  in {
    checks.deploy = pkgs.testers.runNixOSTest {
      name = "deploy";
      nodes.host = {
        imports = [(lib'.checkHost [name])];
        # As on a fleet host: the box starts from its profile.
        bulkhead.testHost = lib.mkForce false;
        bulkhead.addresses.lan = "10.77.0.5";
        virtualisation.additionalPaths = [first changed stale];
      };
      testScript = ''
        unit = "container@${machine}.service"
        profile = "/nix/var/nix/profiles/per-container/${machine}/system"

        def deploy(path):
            # deploy-rs sets the profile with nix-env, which creates no
            # parent directory, then runs the activation in it. nix-env
            # fails on the test host's read-only store; ln, like nix-env,
            # fails when the directory is missing.
            host.succeed(f"ln -sfn {path} {profile}")
            return host.execute(f"PROFILE={profile} {profile}/deploy-rs-activate 2>&1")

        def in_box(cmd):
            return host.succeed(f"systemd-run -M ${machine} -E PATH=/run/current-system/sw/bin --wait --pipe --quiet -- /run/current-system/sw/bin/sh -c '{cmd}'")

        def nginx_pid():
            return host.succeed("systemctl -M ${machine} show -p MainPID --value nginx.service").strip()

        def leader():
            return host.succeed("machinectl show ${machine} -p Leader --value").strip()

        host.wait_for_unit("multi-user.target")

        with subtest("a box without a profile is skipped"):
            assert host.succeed(f"systemctl show -p ConditionResult --value {unit}").strip() == "no"
            host.fail(f"systemctl is-failed --quiet {unit}")

        with subtest("the first deploy starts the box"):
            status, out = deploy("${first}")
            assert status == 0, out
            host.wait_until_succeeds("systemctl -M ${machine} is-active nginx.service")

        with subtest("the box reads the host's LAN address"):
            routes = in_box("ip route")
            assert "10.77.0.5 via" in routes, routes

        with subtest("a deploy restarts only the changed unit"):
            before = (leader(), nginx_pid())
            status, out = deploy("${changed}")
            assert status == 0, out
            host.wait_until_succeeds("systemctl -M ${machine} is-active nginx.service")
            assert leader() == before[0], "the container restarted"
            assert nginx_pid() != before[1], "nginx kept running its old configuration"
            assert "BULKHEAD_DEPLOY=changed" in host.succeed("systemctl -M ${machine} show -p Environment nginx.service")

        with subtest("a deploy for another contract fails and leaves the box"):
            before = (leader(), nginx_pid())
            status, out = deploy("${stale}")
            assert status != 0, "the activation took a system for another contract"
            assert "deploy the host first" in out, out
            assert (leader(), nginx_pid()) == before, "the box changed"
            # deploy-rs rolls the profile back.
            host.succeed("ln -sfn ${changed} " + profile)

        with subtest("a container refuses a system for another contract"):
            host.succeed("ln -sfn ${stale} " + profile)
            host.fail(f"systemctl restart {unit}")
            assert "deploy the box" in host.succeed(f"journalctl -u {unit} --no-pager")
      '';
    };

    checks.stale-profiles = pkgs.runCommand "stale-profiles" {} ''
      boxes() { mkdir -p "$1/$2"; printf %s "$3" > "$1/$2/machine"; }
      # The previous system ran gone, kept and long-name-a; the new one runs
      # kept and long-name-b, whose machine name long-name-a shared.
      boxes old gone gone
      boxes old kept kept
      boxes old long-name-a long-name
      boxes new kept kept
      boxes new long-name-b long-name
      mkdir -p profiles/gone profiles/kept profiles/long-name profiles/foreign data/gone

      ${lib'.staleProfiles pkgs} old new profiles

      [ ! -e profiles/gone ]
      [ -d profiles/kept ] && [ -d profiles/long-name ] && [ -d profiles/foreign ] && [ -d data/gone ]
      # At boot there is no previous system.
      ${lib'.staleProfiles pkgs} missing new profiles
      touch $out
    '';
  };
}
