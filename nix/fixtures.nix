# Boxes the checks of this repository run against. They pin the wrapper's
# behaviour for
#
# - a NixOS box with data, an edge, a LAN segment, a confined unit, a
#   credential with a test value, a test module, a test script, a unit
#   that needs the network during boot and migrations before a unit;
# - a pod with data, an edge through the proxy, a credential, a segment, a
#   port below 1024, a host directory, a device, a second container that
#   shares its slice, migrations before and after a container and a test
#   script that runs in one of its containers;
# - a pod without a user namespace, with data of a second generation, a
#   credential and a test container.
#
# box-check-a, the edges' target, reaches every public port, and
# box-check-hostids one of them. The others declare no `internet`.
#
# box-check-b and box-check-pod bring box-check-a along as their edge's
# target, box-check-b directly and box-check-pod through the proxy, and the
# stranger comes with every check, since this repository sets
# `bulkhead.checks.proxy`. nix/fence.nix runs all of them on one host.
{lib, ...}: let
  # nginx on 8080, the smallest unit a check can confine, score and connect to.
  fixture = {
    name,
    data ? null,
    reaches ? [],
    segments ? {},
  }: {
    inherit data reaches segments;
    ports.http = 8080;
    health.endpoints.http.path = "/";
    confine = ["nginx"];
    box = {ports, ...}: {
      system.stateVersion = "26.05";
      services.nginx = {
        enable = true;
        virtualHosts.default = {
          default = true;
          listen = [
            {
              addr = "0.0.0.0";
              port = ports.http;
            }
          ];
          locations."/".return = "200 ${name}";
        };
      };
    };
  };

  # A busybox image that runs `cmd`, the smallest a check can connect to.
  image = pkgs: name: cmd:
    pkgs.dockerTools.streamLayeredImage {
      inherit name;
      tag = "latest";
      contents = [pkgs.busybox];
      extraCommands = "mkdir -p srv && echo ${name} > srv/index.html";
      config.Cmd = cmd;
    };
  httpd = port: ["httpd" "-f" "-p" (toString port) "-h" "/srv"];

  b = fixture {
    name = "box-check-b";
    # The test host's bridge `lanseg`, which it keeps for the LAN checks.
    # Routed through the LAN peer the test script puts at 10.77.0.2.
    segments.lanseg = {
      address = "10.77.0.10/24";
      gateway = "10.77.0.2";
    };
    reaches = [
      {
        service = "box-check-a";
        port = "http";
      }
    ];
  };
in {
  flake.boxes = {
    box-check-a =
      fixture {
        name = "box-check-a";
        data = "/var/lib/box-check-a";
      }
      // {
        internet = true;
        # The pod reaches it through the proxy at this name.
        domain.name = "a.box-check.test";
        # The example host runs it; the box checks' test host skips the
        # comparison.
        hosts = ["example"];
        # Devices on two host interfaces reach it at one LAN address, and
        # devices in the tailnet at the host's.
        lan = {
          tailnet = true;
          interfaces = ["lanseg" "lanseg2"];
          address = "10.77.0.100";
          ports."8080" = "http";
        };
      };

    box-check-b =
      b
      // {
        # `witness` starts only where the credential holds its test value
        # and the test module ran, so a box that boots without a failed unit
        # took both.
        credentials.token = {
          file = /dev/null;
          test = "box-check-token";
        };
        test.box.environment.etc."box-check-test".text = "";
        # A due migration before nginx and one whose check skips it.
        migrations = _: {
          seed = {
            check = "[ ! -e /var/lib/seeded ]";
            before = ["nginx"];
            script = "echo seeded > /var/lib/seeded";
          };
          skipped = {
            check = "exit 1";
            before = ["nginx"];
            script = "echo ran > /var/lib/skipped";
          };
        };
        test.script = ''
          page = as_proxy(f"curl -fsS http://{box.address}:{box.ports['http']}/")
          assert page == "box-check-b", page
          assert box.connects(boxes["box-check-a"], "http")
          with subtest("migrations run before their units"):
              seeded = int(box.succeed("systemctl show -P ActiveEnterTimestampMonotonic migrate-seed.service"))
              started = int(box.succeed("systemctl show -P ExecMainStartTimestampMonotonic nginx.service"))
              assert 0 < seeded < started, (seeded, started)
              box.succeed("test -e /var/lib/seeded")
              box.fail("test -e /var/lib/skipped")
              # A restart of nginx runs the check of `seed` again, which
              # finds its marker.
              box.succeed("systemctl restart nginx.service")
              box.wait_until_succeeds("journalctl -u migrate-seed.service | grep -c 'is not due' | grep -qx 1")
        '';
        # network-at-boot connects to box-check-a once, without retry.
        nixos.systemd.services."container@box-check-b".after = ["container@box-check-a.service"];
        box = {
          config,
          edges,
          pkgs,
          ...
        }: {
          imports = [b.box];
          # Connects once during boot to the host's resolver, the proxy and
          # its edge, so a box without network at boot fails its check.
          # box-check-a booted first (see `nixos` above).
          systemd.services.network-at-boot = let
            hostAddress = lib.head config.networking.nameservers;
            nc = "${pkgs.netcat-openbsd}/bin/nc -z -w 3";
          in {
            wantedBy = ["multi-user.target"];
            before = ["multi-user.target"];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
            };
            script = ''
              ${nc} ${hostAddress} 53
              ${nc} ${hostAddress} 80
              ${nc} ${lib.replaceStrings [":"] [" "] edges.box-check-a.http}
            '';
          };
          systemd.services.witness = {
            wantedBy = ["multi-user.target"];
            serviceConfig.LoadCredential = ["token"];
            script = ''
              [ "$(cat "$CREDENTIALS_DIRECTORY/token")" = box-check-token ]
              [ -e /etc/box-check-test ]
              exec sleep infinity
            '';
          };
        };
      };
  };

  # A `lan` address next to a routed segment, which the example host's
  # evaluation refuses.
  flake.boxes.box-check-lan-routed =
    fixture {
      name = "box-check-lan-routed";
      segments.lanseg = {
        address = "10.77.0.12/24";
        gateway = "10.77.0.2";
      };
    }
    // {
      lan = {
        interfaces = ["lanseg"];
        address = "10.77.0.101";
        ports."8080" = "http";
      };
    };

  # A size the example host does not define, which its evaluation refuses.
  flake.boxes.box-check-huge = fixture {name = "box-check-huge";} // {size = "huge";};

  # No `health`, which the example host's evaluation refuses.
  flake.boxes.box-check-silent = removeAttrs (fixture {name = "box-check-silent";}) ["health"];

  flake.pods = {
    # A stand-in in its check without a word on what the check then proves,
    # an endpoint on a port it does not declare, and a reason for no endpoints
    # next to them, all of which the example host's evaluation refuses.
    box-check-stand-in = {
      ports.http = 8080;
      health = {
        none = "it has two";
        endpoints = {
          http.path = "/";
          missing.path = "/";
        };
      };
      containers = {pkgs, ...}: {web.imageStream = image pkgs "box-check-stand-in" (httpd 8080);};
      test.containers = {pkgs, ...}: {web.imageStream = image pkgs "box-check-stand-in" (httpd 8080);};
    };

    # busybox httpd on port 80 as a user other than root, which binds there
    # with `lowPorts` only.
    box-check-pod = {
      ports.http = 80;
      health.endpoints.http.path = "/";
      lowPorts = true;
      segments.lanseg.address = "10.77.0.11/24";
      data = "/var/lib/box-check-pod";
      # Nothing reads this path: the checks encrypt a value of their own,
      # and the example host is never activated.
      credentials.token = {
        file = /dev/null;
        uid = 1000;
      };
      reaches = [
        {
          service = "box-check-a";
          port = "http";
          via = "proxy";
        }
      ];
      containers = {pkgs, ...}: {
        web = {
          imageStream = image pkgs "box-check-pod" (httpd 80);
          user = "1000:1000";
          volumes = [
            "/var/lib/box-check-pod:/data"
            # A host directory outside `data`, as a NAS's share.
            "/srv/box-check-share:/share"
          ];
          extraOptions = ["--device=/dev/box-check-device"];
        };
        idle = {
          imageStream = image pkgs "box-check-pod-idle" ["sleep" "infinity"];
          user = "1000:1000";
        };
        # The image of `idle` a second time, as the workers of one program
        # share theirs.
        idle-twin = {
          imageStream = image pkgs "box-check-pod-idle" ["sleep" "infinity"];
          user = "1000:1000";
        };
      };
      # A due migration before `web`, one whose check skips it, and one
      # after `web` that reaches it.
      migrations = {pkgs, ...}: let
        step = name: script: {
          imageStream = image pkgs "box-check-pod-${name}" ["sh" "-c" script];
          volumes = ["/var/lib/box-check-pod:/data"];
        };
      in {
        seed = {
          check = ''[ ! -e "$1/seeded" ]'';
          before = ["web"];
          container = step "seed" "echo seeded > /data/seeded";
        };
        skipped = {
          check = "exit 1";
          before = ["web"];
          container = step "skipped" "echo ran > /data/skipped";
        };
        served = {
          check = "exit 0";
          after = ["web"];
          container = step "served" "wget -qO /data/served http://127.0.0.1/";
        };
      };
      test.script = ''
        page = box.succeed("wget -qO- http://127.0.0.1/", container="web").strip()
        assert page == "box-check-pod", page
        with subtest("migrations run around their containers"):
            seed = "box-box-check-pod-migrate-seed.service"
            web = "podman-box-box-check-pod-web.service"
            host.wait_for_unit("box-box-check-pod-migrate-served.service")
            seeded = int(host.succeed(f"systemctl show -P ActiveEnterTimestampMonotonic {seed}"))
            started = int(host.succeed(f"systemctl show -P ExecMainStartTimestampMonotonic {web}"))
            assert 0 < seeded < started, (seeded, started)
            box.succeed("test -e /data/seeded", container="web")
            box.fail("test -e /data/skipped", container="web")
            served = box.succeed("cat /data/served", container="web").strip()
            assert served == "box-check-pod", served
            # A restart of `web` runs the check of `seed` again, which finds
            # its marker.
            host.succeed(f"systemctl restart {web}")
            host.wait_until_succeeds(f"journalctl -u {seed} | grep -c 'is not due' | grep -qx 1")
        # agenix decrypted the credential owned by the container's user.
        owner = box.succeed("stat -c '%u %a' /run/secrets/token", container="web").strip()
        assert owner == "1000 400", owner
      '';
    };

    # A migration that widens its confinement and names a container the pod
    # does not run, which the example host's evaluation refuses.
    box-check-migration-refused = {
      ports.http = 8080;
      health.none = "its evaluation fails, so it never runs";
      containers = {pkgs, ...}: {
        web.imageStream = image pkgs "box-check-migration-refused" (httpd 8080);
      };
      migrations = {pkgs, ...}: {
        wide = {
          check = "exit 1";
          before = ["missing"];
          container = {
            imageStream = image pkgs "box-check-migration-refused-wide" ["true"];
            extraOptions = ["--network=host"];
          };
        };
      };
    };

    # Runs as its own host user and group, without a user namespace.
    # Its own container exits at once; the check runs the test container in
    # its place.
    box-check-hostids = {
      ports.http = 8080;
      health.endpoints.http = {
        path = "/";
        untested = "its own container exits at once, and a test container answers in its place";
      };
      # One of the two ports the fence check's public host listens on.
      internet = [9999];
      hostIds = {
        uid = 1500;
        gid = 1500;
        reason = "the check covers a box without a user namespace";
      };
      data = "/var/lib/box-check-hostids";
      dataGeneration = 2;
      credentials.token = /dev/null;
      containers = {pkgs, ...}: {
        web = {
          imageStream = image pkgs "box-check-hostids" ["false"];
          volumes = ["/var/lib/box-check-hostids:/data"];
        };
      };
      test.containers = {pkgs, ...}: {
        web = {
          imageStream = image pkgs "box-check-hostids" (httpd 8080);
          volumes = ["/var/lib/box-check-hostids:/data"];
        };
      };
    };
  };

  bulkhead.checks = {
    # The fixtures above and the boxes of examples/shared-postgres.
    boxes = lib.mkForce ["box-check-b" "box-check-pod" "box-check-hostids" "postgres" "linkding" "freshrss"];
    proxy = true;
  };
}
