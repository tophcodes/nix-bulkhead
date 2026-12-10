# A host that runs every fixture box behind both adapters. It has no hardware
# behind it and is never activated: `nix flake check` evaluates it, so a
# change that stops a box from evaluating, or trips one of the host's
# assertions, fails here.
{
  config,
  inputs,
  lib,
  self,
  ...
}: let
  host = self.nixosConfigurations.example.config;
in {
  # The declaration README.md shows, word for word.
  flake.boxes.notes = {
    domain.name = "notes.example.org";
    ports.http = 8080;
    # notes opens connections to the search service's `http` port.
    reaches = [
      {
        service = "search";
        port = "http";
      }
    ];
    data = "/var/lib/notes";
    confine = ["nginx"];

    box = {
      ports,
      edges,
      ...
    }: {
      system.stateVersion = "26.05";
      services.nginx = {
        enable = true;
        virtualHosts.default = {
          listen = [
            {
              addr = "0.0.0.0";
              port = ports.http;
            }
          ];
          root = "/var/lib/notes/site";
          # edges.search.http is "<address>:<port>" of the search box.
          locations."/search/".proxyPass = "http://${edges.search.http}";
        };
      };
    };
  };

  # The target of notes' edge, without a domain: only notes reaches it.
  flake.boxes.search = {
    ports.http = 8080;
    box = {ports, ...}: {
      system.stateVersion = "26.05";
      services.nginx = {
        enable = true;
        virtualHosts.default = {
          listen = [
            {
              addr = "0.0.0.0";
              port = ports.http;
            }
          ];
          locations."/".return = "200 search";
        };
      };
    };
  };

  flake.nixosConfigurations.example = inputs.nixpkgs.lib.nixosSystem {
    modules =
      map (n: self.modules.nixos.${n}) [
        "box-check-a"
        "box-check-b"
        "box-check-pod"
        "box-check-hostids"
        "box-check-stranger"
        "notes"
        "search"
        "bulkhead-traefik"
        "bulkhead-agenix-rekey"
      ]
      ++ [
        # agenix-rekey's option, which this host only collects.
        {
          options.age.secrets = lib.mkOption {
            type = lib.types.attrsOf (lib.types.submodule ({name, ...}: {
              freeformType = lib.types.attrsOf lib.types.anything;
              options.path = lib.mkOption {
                type = lib.types.str;
                default = "/run/agenix/${name}";
              };
            }));
          };
        }
        {
          nixpkgs.hostPlatform = "x86_64-linux";
          system.stateVersion = "26.05";
          boot.loader.systemd-boot.enable = true;
          fileSystems."/" = {
            device = "/dev/disk/by-label/nixos";
            fsType = "ext4";
          };

          # The host box-check-a lists in its `hosts`.
          networking.hostName = "example";

          networking.useNetworkd = true;
          # The bridge box-check-b and box-check-pod join.
          systemd.network.netdevs.lanseg.netdevConfig = {
            Kind = "bridge";
            Name = "lanseg";
          };

          services.traefik.enable = true;
          bulkhead.addresses.lan = "10.77.0.1";
          bulkhead.traefik.tls.certResolver = "letsencrypt";
        }
      ];
  };

  # Forces the evaluation without building the closure, and pins what the
  # adapters make of the fixtures.
  perSystem = {pkgs, ...}: let
    expect = what: actual: wanted:
      lib.assertMsg (actual == wanted) "${what}: got ${builtins.toJSON actual}, want ${builtins.toJSON wanted}";
    podOwner = toString ((config.bulkhead.lib.placementOf "box-check-pod").uidBase + 1000);
    http = host.services.traefik.dynamicConfigOptions.http;
    failed = config: map (a: a.message) (lib.filter (a: !a.assertion) config.assertions);
    lanRouted = self.nixosConfigurations.example.extendModules {
      modules = [self.modules.nixos.box-check-lan-routed];
    };
    elsewhere = self.nixosConfigurations.example.extendModules {
      modules = [{networking.hostName = lib.mkForce "elsewhere";}];
    };
  in {
    checks.examples = assert expect "the pod's credential in agenix" host.age.secrets.box-box-check-pod-token {
      rekeyFile = /dev/null;
      owner = podOwner;
      group = podOwner;
      mode = "0400";
      path = "/run/agenix/box-box-check-pod-token";
    };
    assert expect "the router of box-check-a" http.routers.box-check-a {
      service = "box-check-a";
      rule = "Host(`a.box-check.test`)";
      entryPoints = ["websecure"];
      tls.certResolver = "letsencrypt";
    };
    assert expect "a box on a host its `hosts` does not list" (failed elsewhere.config) [
      "box 'box-check-a' runs on 'elsewhere', which its `hosts` does not list"
    ];
    assert expect "a `lan` address next to a routed segment" (lib.elem
      "box 'box-check-lan-routed' takes connections at a `lan` address and routes the house network through a segment, which sends the replies past its host"
      (failed lanRouted.config))
    true;
    assert expect "an edge to a native service" (config.bulkhead.lib.edgeKind "box-check-b" {
      via = "direct";
      service = "domain-check";
    }) "runtime";
    assert expect "a `lan` address on two interfaces" (config.bulkhead.lib.fenceOf "box-check-a").lan [
      {
        interfaces = ["lanseg" "lanseg2"];
        address = "10.77.0.100";
        port = 8080;
        target = 8080;
      }
    ];
    assert expect "an edge over the LAN" (config.bulkhead.lib.edgeKind "box-check-b" {
      via = "lan";
      service = "box-check-a";
    }) "lan";
      pkgs.writeText "examples" ''
        ${builtins.unsafeDiscardStringContext self.nixosConfigurations.example.config.system.build.toplevel.drvPath}
      '';
  };
}
