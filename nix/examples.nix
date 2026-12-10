# A host that runs every fixture box and the boxes of examples/shared-postgres
# behind both adapters. It has no hardware behind it and is never activated:
# `nix flake check` evaluates it, so a change that stops a box from
# evaluating, or trips one of the host's assertions, fails here.
{
  config,
  inputs,
  lib,
  self,
  ...
}: let
  host = self.nixosConfigurations.example.config;
in {
  flake.nixosConfigurations.example = inputs.nixpkgs.lib.nixosSystem {
    modules =
      map (n: self.modules.nixos.${n}) [
        "box-check-a"
        "box-check-b"
        "box-check-pod"
        "box-check-hostids"
        "box-check-stranger"
        "postgres"
        "linkding"
        "freshrss"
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
          # The address box-check-remote reaches this host at.
          bulkhead.addresses.tailnet = "100.77.0.1";
          # The router of domain-check, the native service box-check-remote
          # reaches from another host.
          services.traefik.dynamicConfigOptions.http = {
            routers.domain-check = {
              rule = "Host(`d.example.test`)";
              service = "domain-check";
            };
            services.domain-check.loadBalancer.servers = [{url = "http://127.0.0.1:8090";}];
          };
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
    # The failed assertions of the example host with `module` added, as a box's
    # host module (`nixos`) would add it.
    failedWith = module: failed (self.nixosConfigurations.example.extendModules {modules = [module];}).config;
    machineB = (config.bulkhead.lib.placementOf "box-check-b").machine;
    # A test host with a credential whose generator reads another secret.
    dependent =
      (inputs.nixpkgs.lib.nixosSystem {
        modules = [
          "${inputs.nixpkgs}/nixos/modules/virtualisation/qemu-vm.nix"
          (config.bulkhead.lib.checkHost [])
          {
            nixpkgs.hostPlatform = "x86_64-linux";
            system.stateVersion = "26.05";
            bulkhead.secrets.box-check-dependent = {
              file = /dev/null;
              generator = {
                script = "alnum";
                dependencies = ["box-check-other"];
              };
            };
          }
        ];
      }).config;
  in {
    checks.examples = assert expect "the pod's credential in agenix" host.age.secrets.box-box-check-pod-token {
      rekeyFile = /dev/null;
      owner = podOwner;
      group = podOwner;
      mode = "0400";
      path = "/run/agenix/box-box-check-pod-token";
    };
    assert expect "linkding's database password in both boxes" (map (n: removeAttrs host.age.secrets.${n} ["path"]) ["box-linkding-db-password" "box-postgres-linkding"]) (lib.replicate 2 {
      rekeyFile = ../examples/shared-postgres/secrets/linkding-db-password.age;
      generator.script = "alnum";
    });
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
    assert expect "a host module that adds a capability to a NixOS box" (failedWith {
      containers.${machineB}.additionalCapabilities = ["CAP_SYS_MODULE"];
    }) [
      "the host module of box 'box-check-b' changes `additionalCapabilities` of its container, which bulkhead sets to confine the box"
    ];
    assert expect "a host module that widens a pod container" (failedWith {
      virtualisation.oci-containers.containers.box-box-check-pod-web.extraOptions = ["--security-opt=seccomp=unconfined"];
    }) [
      "the host module of box 'box-check-pod' changes `extraOptions` of its container 'web', which bulkhead sets to confine the box"
    ];
    assert expect "a module that replaces the fence" (failedWith {
      systemd.services.box-firewall.serviceConfig.ExecStart = lib.mkForce "/run/current-system/sw/bin/true";
    }) [
      "a module changes `ExecStart` of box-firewall.service, which loads the boxes' fence"
    ];
    assert expect "a host module that binds a host file into a NixOS box" (failedWith {
      containers.${machineB}.bindMounts."/etc/box-check-bound" = {
        hostPath = "/etc/hostname";
        isReadOnly = true;
      };
    }) [];
    assert expect "a box check of a generator that reads another secret" (builtins.tryEval dependent.age.secrets.box-check-dependent.file.drvPath).success false;
    assert expect "an edge over the LAN" (config.bulkhead.lib.edgeKind "box-check-b" {
      via = "lan";
      service = "box-check-a";
    }) "lan";
      pkgs.writeText "examples" ''
        ${builtins.unsafeDiscardStringContext self.nixosConfigurations.example.config.system.build.toplevel.drvPath}
      '';
  };
}
