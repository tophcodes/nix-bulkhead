# The database linkding and freshrss share, without a domain. Each box on
# the host that reaches its `postgres` port gets a database and a user of
# its own name, the password from that box's own `db-password` credential,
# and one pg_hba line that admits that user from that box's address only.
# The box module receives only its own edges, so these come from the flake's
# edges and placements.
{
  config,
  lib,
  ...
}: let
  clients = lib.attrNames (lib.filterAttrs (_: lib.any (e: e.service == "postgres" && e.kind == "direct")) config.flake.serviceEdges);
  addressOf = name: (config.bulkhead.lib.placementOf name).localAddress;
in {
  flake.boxes.postgres = {
    ports.postgres = 5432;
    health.none = "postgres speaks no HTTP; its test script asks it a query";
    data = "/var/lib/postgresql";
    # The client's `db-password` declaration, so both boxes decrypt the same
    # file.
    credentials = lib.genAttrs clients (name: config.flake.boxes.${name}.credentials.db-password);
    test.script = ''
      assert box.succeed("runuser -u postgres -- psql -tAc 'select 1'").strip() == "1"
    '';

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
}
