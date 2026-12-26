# A host that runs every fixture box and the boxes of examples/shared-postgres
# behind both adapters, and the systems of its NixOS boxes. It has no hardware behind it and is never activated:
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
    huge = self.nixosConfigurations.example.extendModules {
      modules = [self.modules.nixos.box-check-huge];
    };
    migrationRefused = self.nixosConfigurations.example.extendModules {
      modules = [self.modules.nixos.box-check-migration-refused];
    };
    silent = self.nixosConfigurations.example.extendModules {
      modules = [self.modules.nixos.box-check-silent];
    };
    standIn = self.nixosConfigurations.example.extendModules {
      modules = [self.modules.nixos.box-check-stand-in];
    };
    # The example host with box-check-huge and a size `huge` of its own.
    hugeDefined = huge.extendModules {
      modules = [
        {
          bulkhead.sizes.huge = {
            memory = "64G";
            tasks = "infinity";
          };
        }
      ];
    };
    elsewhere = self.nixosConfigurations.example.extendModules {
      modules = [{networking.hostName = lib.mkForce "elsewhere";}];
    };
    # The failed assertions of the example host with `module` added, as a box's
    # host module (`nixos`) would add it.
    failedWith = module: failed (self.nixosConfigurations.example.extendModules {modules = [module];}).config;
    machineB = (config.bulkhead.lib.placementOf "box-check-b").machine;
    # A test host with a credential file named by a string with a store
    # context, as `inputs.self + "/secrets/x.age"` gives it.
    contextual =
      (inputs.nixpkgs.lib.nixosSystem {
        modules = [
          "${inputs.nixpkgs}/nixos/modules/virtualisation/qemu-vm.nix"
          (config.bulkhead.lib.checkHost [])
          {
            nixpkgs.hostPlatform = "x86_64-linux";
            system.stateVersion = "26.05";
            bulkhead.secrets.box-check-contextual = {
              file = "${self}/flake.nix";
              generator = null;
            };
          }
        ];
      }).config;
    # box-check-a with a nixpkgs configuration of its own, on the example host.
    optedOut = (config.bulkhead.lib.mkBoxedService (config.flake.boxes.box-check-a
      // {
        name = "box-check-a";
        boxSystem.config.allowUnfree = true;
      })).systemFor {host = "example";};
    # The adapter with deploy-rs' activate.custom reduced to the system.
    deployRs = config.bulkhead.lib.deployRsProfiles {
      host = "example";
      deployRs.activate.custom = system: _: system;
    };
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
    assert expect "a service without a size" config.flake.services.box-check-b.size "md";
    assert expect "a host that raises `md`'s memory" (failedWith {bulkhead.sizes.md.memory = "4G";}) [];
    assert expect "the sizes of a host that raises `md`'s memory" (self.nixosConfigurations.example.extendModules {modules = [{bulkhead.sizes.md.memory = "4G";}];}).config.bulkhead.sizes {
      sm = {
        memory = "512M";
        tasks = 512;
      };
      md = {
        memory = "4G";
        tasks = 2048;
      };
      lg = {
        memory = "8G";
        tasks = 8192;
      };
      xl = {
        memory = "32G";
        tasks = 32768;
      };
    };
    assert expect "the slice of a box with dashes in its machine name" host.systemd.slices."box-normal-box\\x2dcheck\\x2db".sliceConfig {
      MemoryMax = "2G";
      TasksMax = 2048;
    };
    assert expect "the slice of box-check-b's container" host.systemd.services."container@${machineB}".serviceConfig.Slice "box-normal-box\\x2dcheck\\x2db.slice";
    assert expect "the cgroup parent of the pod's container" (lib.elem "--cgroup-parent=box-normal-box\\x2dcheck\\x2dpo.slice" host.virtualisation.oci-containers.containers.box-box-check-pod-web.extraOptions) true;
    assert expect "a box without `health`" (failed silent.config) [
      "box 'box-check-silent' declares no `health`; it takes the endpoints that answer while the service works in `health.endpoints`, or the reason it has none in `health.none`"
    ];
    assert expect "a pod with a stand-in and an endpoint on an unknown port" (lib.filter (lib.hasInfix "health") (failed standIn.config)) [
      "box 'box-check-stand-in' declares both `health.endpoints` and `health.none`; it takes the endpoints that answer while the service works in `health.endpoints`, or the reason it has none in `health.none`"
      "box 'box-check-stand-in' declares a health endpoint on port 'missing', which it does not list in `ports`"
      "pod 'box-check-stand-in' replaces containers in its check (`test.containers`), so the check cannot vouch for its health endpoint on 'http'; state that in `health.endpoints.http.untested`"
      "pod 'box-check-stand-in' replaces containers in its check (`test.containers`), so the check cannot vouch for its health endpoint on 'missing'; state that in `health.endpoints.missing.untested`"
    ];
    assert expect "a box with a size its host does not define" (failed huge.config) [
      "box 'box-check-huge' declares size 'huge', which host 'example' does not define in bulkhead.sizes"
    ];
    assert expect "a box with a size its host adds" (failed hugeDefined.config) [];
    assert expect "a migration that widens its confinement and names an unknown container" (failed migrationRefused.config) [
      "migration 'wide' of box 'box-check-migration-refused' sets its own network, ports, user namespace, user, cgroup, capabilities or security options, which the box sets for it"
      "migration 'wide' of box 'box-check-migration-refused' is ordered against 'missing', which the box does not run"
    ];
    assert expect "the order of a pod's container after its migrations" host.systemd.services.podman-box-box-check-pod-web.requires [
      "box-box-check-pod.service"
      "bulkhead-data-box-check-pod.service"
      "box-box-check-pod-migrate-seed.service"
      "box-box-check-pod-migrate-skipped.service"
    ];
    assert expect "the slice of a box with a size its host adds" hugeDefined.config.systemd.slices."box-normal-box\\x2dcheck\\x2dhu".sliceConfig {
      MemoryMax = "64G";
      TasksMax = "infinity";
    };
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
    assert expect "a box check of a credential file with a store context" (lib.isString contextual.age.secrets.box-check-contextual.file.drvPath) true;
    assert expect "a host in another time zone than its boxes" (failedWith {time.timeZone = "Europe/Berlin";}) [
      "host 'example' runs in time zone Europe/Berlin, and bulkhead.boxSystem puts its boxes in UTC; set bulkhead.boxSystem.hosts.example.timeZone"
    ];
    assert expect "a box with its own nixpkgs configuration" (optedOut.config.nixpkgs.config.allowUnfree or false) true;
    assert expect "the host of a box with its own nixpkgs configuration" (failed host) [];
    assert expect "a box's `boxSystem` with a field it cannot set" (builtins.tryEval (config.bulkhead.lib.boxSystemFor "example" {timeZone = "UTC";})).success false;
    assert expect "the deploy-rs profiles of the example host" (lib.mapAttrs (_: p: p.profilePath) deployRs.profiles) {
      box-box-check-a = "/nix/var/nix/profiles/per-container/box-check-a/system";
      box-box-check-b = "/nix/var/nix/profiles/per-container/box-check-b/system";
      box-box-check-stranger = "/nix/var/nix/profiles/per-container/box-check-st/system";
      box-freshrss = "/nix/var/nix/profiles/per-container/freshrss/system";
      box-linkding = "/nix/var/nix/profiles/per-container/linkding/system";
      box-postgres = "/nix/var/nix/profiles/per-container/postgres/system";
    };
      pkgs.writeText "examples" ''
        ${builtins.unsafeDiscardStringContext self.nixosConfigurations.example.config.system.build.toplevel.drvPath}
        ${lib.concatMapStringsSep "\n" (s: builtins.unsafeDiscardStringContext s.config.system.build.toplevel.drvPath) (lib.attrValues self.boxSystems.example)}
      '';
  };
}
