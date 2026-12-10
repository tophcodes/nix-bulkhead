# FreshRSS, a feed reader, with its database on the postgres box.
{lib, ...}: {
  flake.boxes.freshrss = {
    domain.name = "rss.example.org";
    ports.http = 8080;
    # FreshRSS fetches the feeds it subscribes to.
    internet = true;
    reaches = [
      {
        service = "postgres";
        port = "postgres";
      }
    ];
    data = "/var/lib/freshrss";
    user = "freshrss";
    confine = ["nginx" "phpfpm-freshrss"];
    # `agenix generate` writes both files. The postgres box reads
    # `db-password` from this declaration.
    credentials = {
      db-password = {
        file = ./secrets/freshrss-db-password.age;
        generator.script = "alnum";
      };
      admin-password = {
        file = ./secrets/freshrss-admin-password.age;
        generator.script = "alnum";
      };
    };
    # The page answers, and the entry table of the default user `admin`
    # belongs to freshrss's database user. FreshRSS names a user's tables
    # `freshrss_<user>_<table>`.
    test.script = ''
      as_proxy(f"curl -fsS -o /dev/null http://{box.address}:{box.ports['http']}/")
      owner = boxes["postgres"].succeed(
          "runuser -u postgres -- psql -d freshrss -tAc "
          "\"select tableowner from pg_tables where tablename = 'freshrss_admin_entry'\""
      ).strip()
      assert owner == "freshrss", owner
    '';

    box = {
      config,
      ports,
      edges,
      ...
    }: let
      postgres = lib.splitString ":" edges.postgres.postgres;
      credential = id: "/run/credentials/freshrss-config.service/${id}";
      freshrssId = toString config.users.users.freshrss.uid;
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

      # The pool's master runs as the pool user from the start. As root it
      # would look the user up by name, and a confined unit has no
      # /etc/passwd to look in.
      # nixpkgs' pool unit carries almost no sandboxing; these are the
      # settings the freshrss module gives its own units, plus no
      # capabilities and only the address families PHP uses.
      systemd.services.phpfpm-freshrss = {
        confinement.packages = [config.services.freshrss.package];
        serviceConfig = {
          User = "freshrss";
          Group = "freshrss";
          BindPaths = [config.services.freshrss.dataDir];
          CapabilityBoundingSet = "";
          DeviceAllow = "";
          LockPersonality = true;
          NoNewPrivileges = true;
          PrivateDevices = true;
          PrivateTmp = true;
          PrivateUsers = true;
          ProcSubset = "pid";
          ProtectClock = true;
          ProtectControlGroups = true;
          ProtectHome = true;
          ProtectHostname = true;
          ProtectKernelLogs = true;
          ProtectKernelModules = true;
          ProtectKernelTunables = true;
          ProtectProc = "invisible";
          ProtectSystem = lib.mkForce "strict";
          RemoveIPC = true;
          RestrictAddressFamilies = lib.mkForce ["AF_UNIX" "AF_INET" "AF_INET6"];
          RestrictNamespaces = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          SystemCallArchitectures = "native";
          # php-fpm changes the owner of its socket and its own limits, so
          # the freshrss module's "~@privileged" and "~@resources" kill it.
          SystemCallFilter = ["@system-service"];
          UMask = "0007";
        };
      };
      # The pool config names users by number: php-fpm resolves a name even
      # when it does not switch users. A master that is not root cannot hand
      # the socket to nginx either, so the socket stays the pool's and nginx
      # joins the pool's group.
      services.phpfpm.pools.freshrss.settings = {
        user = lib.mkForce freshrssId;
        group = lib.mkForce freshrssId;
        "listen.owner" = lib.mkForce freshrssId;
        "listen.group" = lib.mkForce freshrssId;
        "listen.mode" = lib.mkForce "0660";
      };
      users.users.nginx.extraGroups = ["freshrss"];
      # The confined nginx sees the pool's socket only where it binds it.
      systemd.services.nginx.serviceConfig.BindPaths = ["/run/phpfpm"];
      services.nginx.virtualHosts.freshrss.listen = [
        {
          addr = "0.0.0.0";
          port = ports.http;
        }
      ];
    };
  };
}
