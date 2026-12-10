# FreshRSS, a feed reader, with its database on the postgres box.
{lib, ...}: {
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
}
