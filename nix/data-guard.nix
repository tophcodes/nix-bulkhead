# A box whose data was initialized on its host refuses to start without it:
#
#     nix build .#checks.x86_64-linux.data-guard
#
# One host runs a NixOS box, a pod and a pod without a user namespace. The
# test empties, removes and swaps the data directory of each, takes away the
# mount one lies on, and reads whether the box starts.
{config, ...}: let
  lib' = config.bulkhead.lib;
  inherit (lib'.placementOf "box-check-a") machine;
in {
  perSystem = {pkgs, ...}: let
    # A mount no other unit pulls in, as a disk with `nofail` is not ordered
    # before the boxes.
    mount = pkgs.writeText "data.mount" ''
      [Mount]
      What=/srv/disk
      Where=/var/lib/box-check-a
      Type=none
      Options=bind
    '';
  in {
    checks.data-guard = pkgs.testers.runNixOSTest {
      name = "data-guard";
      nodes.host = lib'.checkHost ["box-check-a" "box-check-pod" "box-check-hostids"];
      testScript = ''
        # The unit that starts each box, the one that runs its service, and
        # the generation its fixture declares.
        boxes = {
            "box-check-a": ("container@${machine}.service", "container@${machine}.service", 1),
            "box-check-pod": ("box-box-check-pod.service", "podman-box-box-check-pod-web.service", 1),
            "box-check-hostids": ("box-box-check-hostids.service", "podman-box-box-check-hostids-web.service", 2),
        }

        def guard(name):
            return f"bulkhead-data-{name}.service"

        def data(name):
            return f"/var/lib/{name}"

        def marker(name):
            return f"{data(name)}/bulkhead-marker"

        def record(name):
            return f"/var/lib/bulkhead/data-records/{name}"

        def stop(name):
            host.succeed(f"systemctl stop {boxes[name][1]} {boxes[name][0]}")

        def start(name):
            host.succeed(f"systemctl reset-failed; systemctl start {boxes[name][0]} {boxes[name][1]}")
            host.wait_for_unit(boxes[name][1])

        def guard_log(name):
            # Holds the guard's last run: what it wrote and what systemd
            # wrote about it, at most six lines.
            host.succeed("journalctl --sync")
            return host.succeed(f"journalctl -u {guard(name)} -n 6 --no-pager")

        def refuses(name, reason):
            host.succeed("systemctl reset-failed")
            host.fail(f"systemctl start {boxes[name][1]}")
            assert host.succeed(f"systemctl show -P ActiveState {guard(name)}").strip() == "failed"
            host.fail(f"systemctl is-active --quiet {boxes[name][1]}")
            assert reason in guard_log(name), guard_log(name)

        def ids(name):
            return (
                host.succeed(f"cat {marker(name)}").strip(),
                host.succeed(f"cat {record(name)}").strip(),
            )

        host.wait_for_unit("multi-user.target")

        for name, (_, service, generation) in boxes.items():
            host.wait_for_unit(service)

            with subtest(f"{name}: the first start writes marker and record"):
                marked, recorded = ids(name)
                assert len(marked) == 36, marked
                assert recorded == f"{marked} {generation}", recorded
                # The marker belongs to the box, like the rest of its data.
                owner = host.succeed(f"stat -c %u {data(name)}")
                assert host.succeed(f"stat -c %u {marker(name)}") == owner

            with subtest(f"{name}: a start with its data succeeds"):
                host.succeed(f"echo kept > {data(name)}/state")
                stop(name)
                start(name)
                assert ids(name) == (marked, recorded)

            with subtest(f"{name}: the guard runs for ten units that start within a second"):
                # Every container of a pod starts the guard. systemd refuses
                # the sixth start of a unit within 10 seconds by default.
                host.succeed(f"for i in $(seq 10); do systemctl start {guard(name)} || exit 1; done")
                assert host.succeed(f"systemctl show -P ActiveState {guard(name)}").strip() != "failed"

            with subtest(f"{name}: a start with emptied data fails"):
                stop(name)
                host.succeed(f"cp -a {data(name)} /var/lib/aside", f"rm -rf {data(name)}/*")
                refuses(name, "holds no marker")
                # A second try finds the same state.
                refuses(name, "holds no marker")

            with subtest(f"{name}: a start without the directory fails"):
                host.succeed(f"rm -rf {data(name)}")
                refuses(name, "holds no marker")

            with subtest(f"{name}: a start with other data fails"):
                host.succeed(
                    f"rm -rf {data(name)} && cp -a /var/lib/aside {data(name)}",
                    f"cat /proc/sys/kernel/random/uuid > {marker(name)}",
                )
                refuses(name, "is marked")

            with subtest(f"{name}: the box starts once its data is back"):
                host.succeed(f"rm -rf {data(name)} && mv /var/lib/aside {data(name)}")
                start(name)
                assert ids(name) == (marked, recorded)

            with subtest(f"{name}: a box from before the guard starts and keeps its data"):
                stop(name)
                host.succeed(f"rm {marker(name)} {record(name)}")
                start(name)
                adopted, recorded = ids(name)
                assert adopted != marked and recorded == f"{adopted} {generation}", (adopted, recorded)
                assert host.succeed(f"cat {data(name)}/state").strip() == "kept"
                assert "adopting" in guard_log(name), guard_log(name)

            with subtest(f"{name}: data copied from another host keeps its marker"):
                stop(name)
                host.succeed(f"rm {record(name)}")
                start(name)
                assert ids(name) == (adopted, recorded)

            with subtest(f"{name}: a new generation accepts emptied data"):
                stop(name)
                host.succeed(f"rm -rf {data(name)}/*")
                # As a host that ran another generation before.
                host.succeed(f"echo {adopted} 7 > {record(name)}")
                start(name)
                fresh, recorded = ids(name)
                assert fresh != adopted and recorded == f"{fresh} {generation}", (fresh, recorded)

        with subtest("a container of a pod does not restart on lost data"):
            host.succeed(f"rm -rf {data('box-check-pod')}/*")
            host.succeed("systemctl stop podman-box-box-check-pod-web.service")
            refuses("box-check-pod", "holds no marker")

        with subtest("a box waits for the mount its data lies on"):
            stop("box-check-a")
            host.succeed(
                f"mv {data('box-check-a')} /srv/disk && mkdir {data('box-check-a')}",
                "cat ${mount} > '/run/systemd/system/var-lib-box\\x2dcheck\\x2da.mount'",
                "systemctl daemon-reload",
            )
            start("box-check-a")
            host.succeed(f"mountpoint {data('box-check-a')}")

        with subtest("a box refuses to start when that mount fails"):
            # A file as the source fails a bind mount onto a directory. systemd
            # creates a source that is missing.
            stop("box-check-a")
            host.succeed(f"umount {data('box-check-a')} && mv /srv/disk /srv/lost && touch /srv/disk")
            refuses("box-check-a", "is owned by UID 0")
            host.succeed("rm /srv/disk && mv /srv/lost /srv/disk")
            start("box-check-a")

        with subtest("the guard writes no file through a link the box plants"):
            stop("box-check-a")
            host.succeed(
                f"rm -f {marker('box-check-a')} {record('box-check-a')}",
                f"ln -s /etc/planted {marker('box-check-a')}",
            )
            host.fail(f"systemctl start {guard('box-check-a')}")
            host.fail("test -e /etc/planted")
      '';
    };
  };
}
