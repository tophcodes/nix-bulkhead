# linkding, a bookmark manager, with its database on the postgres box.
{lib, ...}: {
  flake.boxes.linkding = {
    domain.name = "links.example.org";
    ports.http = 9090;
    # linkding fetches the title, description and favicon of each bookmarked
    # page.
    internet = true;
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
    # The database password. The postgres box reads this declaration and sets
    # the password of linkding's database user from the same file.
    # `agenix generate` writes the file.
    credentials.db-password = {
      file = ./secrets/linkding-db-password.age;
      generator.script = "alnum";
    };
    # The login page answers, and the bookmark table belongs to linkding's
    # database user, which it does only after linkding logged in over its
    # edge and ran its migrations. The password linkding's box decrypted logs
    # in to postgres, a wrong one does not, and its 48 characters show it
    # came from `alnum`.
    test.script = {pkgs, ...}: ''
      box.wait_for_unit("linkding.service")
      as_proxy(f"curl -fsS -o /dev/null http://{box.address}:{box.ports['http']}/login/")
      owner = boxes["postgres"].succeed(
          "runuser -u postgres -- psql -d linkding -tAc "
          "\"select tableowner from pg_tables where tablename = 'bookmarks_bookmark'\""
      ).strip()
      assert owner == "linkding", owner

      env = "set -a; . /run/linkding-env/env; set +a"
      psql = f"${pkgs.postgresql}/bin/psql -h {boxes['postgres'].address} -p {boxes['postgres'].ports['postgres']} -U linkding -d linkding -tAc 'select 1'"
      box.succeed(f'{env}; PGPASSWORD="$LD_DB_PASSWORD" {psql}')
      box.fail(f"PGPASSWORD=wrong {psql}")
      password = box.succeed(f'{env}; printf %s "$LD_DB_PASSWORD"')
      assert len(password) == 48, len(password)
    '';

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
      # The module hands the postgres driver to linkding through PYTHONPATH,
      # which is outside the closure a confined unit sees.
      # The serviceConfig closes what the module's own sandbox leaves open:
      # capabilities, address families, namespaces and system calls.
      systemd.services = lib.genAttrs ["linkding-setup" "linkding" "linkding-background-tasks"] (_: {
        confinement.packages = config.services.linkding.package.optional-dependencies.postgres;
        serviceConfig = {
          CapabilityBoundingSet = "";
          DeviceAllow = "";
          LockPersonality = true;
          MemoryDenyWriteExecute = true;
          ProcSubset = "pid";
          RestrictAddressFamilies = ["AF_UNIX" "AF_INET" "AF_INET6"];
          RestrictNamespaces = true;
          SystemCallArchitectures = "native";
          SystemCallFilter = ["@system-service" "~@privileged" "~@resources"];
          UMask = "0077";
        };
      });
    };
  };
}
