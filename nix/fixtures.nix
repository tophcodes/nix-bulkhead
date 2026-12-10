# Boxes the checks of this repository run against. They pin the wrapper's
# behaviour for a NixOS box with data, an edge, a confined unit and a LAN
# segment, and for a pod with data, an edge, a credential and a segment.
#
# box-check-b and box-check-pod each get an isolation check; both bring
# box-check-a along as their edge's target, box-check-b directly and
# box-check-pod through the proxy, and the stranger comes with every check.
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
    apps = ["nginx"];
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
in {
  flake.boxes = {
    box-check-a =
      fixture {
        name = "box-check-a";
        data = "/var/lib/box-check-a";
      }
      // {
        # The pod reaches it through the proxy at this name.
        domain.name = "a.box-check.test";
        # The example host runs it; the box checks' test host skips the
        # comparison.
        hosts = ["example"];
      };
    box-check-b = fixture {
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
  };

  # busybox httpd on 8080 as a user other than root, the smallest image a
  # check can connect to.
  flake.pods.box-check-pod = {
    ports.http = 8080;
    segments.lanseg.address = "10.77.0.11/24";
    data = "/var/lib/box-check-pod";
    # The test host writes a plain file where a secret backend would decrypt
    # one, so nothing reads this path.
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
        imageStream = pkgs.dockerTools.streamLayeredImage {
          name = "box-check-pod";
          tag = "latest";
          contents = [pkgs.busybox];
          extraCommands = "mkdir -p srv && echo box-check-pod > srv/index.html";
          config.Cmd = ["httpd" "-f" "-p" "8080" "-h" "/srv"];
        };
        user = "1000:1000";
        volumes = ["/var/lib/box-check-pod:/data"];
      };
    };
  };

  bulkhead.checks = {
    boxes = lib.mkForce ["box-check-b" "box-check-pod"];
    proxy = true;
  };
}
