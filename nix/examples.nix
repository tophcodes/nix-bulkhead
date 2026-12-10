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
  flake.boxes.linkding = {
    domain.name = "links.example.org";
    ports.http = 9090;
    # linkding opens connections to the postgres service's `postgres` port.
    reaches = [
      {
        service = "postgres";
        port = "postgres";
      }
    ];
    data = "/var/lib/linkding";
    user = "linkding";
    confine = ["linkding" "linkding-setup" "linkding-background-tasks"];
    # The encrypted database password. The example host decrypts no secrets,
    # so the declaration names /dev/null.
    credentials.db-password = /dev/null;

    box = {
      config,
      ports,
      edges,
      ...
    }: let
      # edges.postgres.postgres is "<address>:<port>" of the postgres box.
      postgres = lib.splitString ":" edges.postgres.postgres;
    in {
      system.stateVersion = "26.05";
      services.linkding = {
        enable = true;
        address = "0.0.0.0";
        port = ports.http;
        database = {
          type = "postgres";
          host = lib.head postgres;
          port = lib.toInt (lib.last postgres);
        };
        environmentFile = config.box.credentialFiles.linkding-env.path;
        settings.LD_CSRF_TRUSTED_ORIGINS = "https://links.example.org";
      };
      # Writes the password into an environment file before the linkding
      # units start.
      box.credentialFiles.linkding-env = {
        for = ["linkding-setup" "linkding" "linkding-background-tasks"];
        env.LD_DB_PASSWORD = "db-password";
      };
    };
  };

  flake.boxes.freshrss = {
    domain.name = "rss.example.org";
    ports.http = 8080;
    reaches = [
      {
        service = "postgres";
        port = "postgres";
      }
    ];
    data = "/var/lib/freshrss";
    user = "freshrss";
    confine = ["nginx" "phpfpm-freshrss"];
    credentials = {
      db-password = /dev/null;
      admin-password = /dev/null;
    };

    box = {
      ports,
      edges,
      ...
    }: let
      postgres = lib.splitString ":" edges.postgres.postgres;
      credential = id: "/run/credentials/freshrss-config.service/${id}";
    in {
      system.stateVersion = "26.05";
      services.freshrss = {
        enable = true;
        baseUrl = "https://rss.example.org";
        passwordFile = credential "admin-password";
        database = {
          type = "pgsql";
          host = lib.head postgres;
          port = lib.toInt (lib.last postgres);
          passFile = credential "db-password";
        };
      };
      # freshrss-config is the unit that reads both passwords.
      systemd.services.freshrss-config.serviceConfig.LoadCredential = ["db-password" "admin-password"];
      services.nginx.virtualHosts.freshrss.listen = [
        {
          addr = "0.0.0.0";
          port = ports.http;
        }
      ];
    };
  };

  # The database linkding and freshrss share, without a domain. Each box on
  # this host that reaches its `postgres` port gets a database and a user of
  # its own name, a password from the credential of that name, and one
  # pg_hba line that admits that user from that box's address only. The box
  # module receives only its own edges, so these come from the flake's edges
  # and placements.
  flake.boxes.postgres = let
    clients = lib.attrNames (lib.filterAttrs (_: lib.any (e: e.service == "postgres" && e.kind == "direct")) config.flake.serviceEdges);
    addressOf = name: (config.bulkhead.lib.placementOf name).localAddress;
  in {
    ports.postgres = 5432;
    data = "/var/lib/postgresql";
    # The same encrypted file as the client's own `db-password`.
    credentials = lib.genAttrs clients (_: /dev/null);

    box = {ports, ...}: {
      system.stateVersion = "26.05";
      services.postgresql = {
        enable = true;
        # The module listens on localhost only; the clients connect to the
        # box address.
        settings.listen_addresses = lib.mkForce (addressOf "postgres");
        settings.port = ports.postgres;
        ensureDatabases = clients;
        ensureUsers =
          map (name: {
            inherit name;
            ensureDBOwnership = true;
          })
          clients;
        authentication =
          lib.concatMapStrings (name: ''
            host ${name} ${name} ${addressOf name}/32 scram-sha-256
          '')
          clients;
      };
      # Sets each client's password from its credential on every start.
      # psql reads the file itself, so the password stays out of argv.
      systemd.services.postgresql-setup = {
        serviceConfig.LoadCredential = clients;
        script = lib.mkAfter (lib.concatMapStrings (name: ''
            psql -v ON_ERROR_STOP=1 <<'EOF'
            \set password `cat "$CREDENTIALS_DIRECTORY/${name}"`
            ALTER ROLE "${name}" PASSWORD :'password';
            EOF
          '')
          clients);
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
