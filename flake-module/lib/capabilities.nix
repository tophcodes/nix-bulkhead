# The capabilities and system calls a box keeps, and the sandbox its confined
# units start from, under `config.bulkhead.lib`.
{
  config,
  lib,
  ...
}: let
  lib' = config.bulkhead.lib;
in {
  config.bulkhead.lib = {
    # systemd-nspawn's default capability set (measured on nspawn 260), to
    # which it adds CAP_NET_ADMIN for a container with its own network.
    nspawnCapabilities = [
      "CAP_AUDIT_CONTROL"
      "CAP_AUDIT_WRITE"
      "CAP_CHOWN"
      "CAP_DAC_OVERRIDE"
      "CAP_DAC_READ_SEARCH"
      "CAP_FOWNER"
      "CAP_FSETID"
      "CAP_IPC_OWNER"
      "CAP_KILL"
      "CAP_LEASE"
      "CAP_LINUX_IMMUTABLE"
      "CAP_MKNOD"
      "CAP_NET_BIND_SERVICE"
      "CAP_NET_BROADCAST"
      "CAP_NET_RAW"
      "CAP_SETFCAP"
      "CAP_SETGID"
      "CAP_SETPCAP"
      "CAP_SETUID"
      "CAP_SYS_ADMIN"
      "CAP_SYS_BOOT"
      "CAP_SYS_CHROOT"
      "CAP_SYS_NICE"
      "CAP_SYS_PTRACE"
      "CAP_SYS_RESOURCE"
      "CAP_SYS_TTY_CONFIG"
    ];

    droppedCapabilities = lib.subtractLists lib'.keptCapabilities lib'.nspawnCapabilities;

    # podman's eleven default capabilities, the whole set a container in a
    # boxed pod holds. The isolation check fails a pod whose containers hold
    # anything else.
    podCapabilities = [
      "CAP_CHOWN"
      "CAP_DAC_OVERRIDE"
      "CAP_FOWNER"
      "CAP_FSETID"
      "CAP_KILL"
      "CAP_NET_BIND_SERVICE"
      "CAP_SETFCAP"
      "CAP_SETGID"
      "CAP_SETPCAP"
      "CAP_SETUID"
      "CAP_SYS_CHROOT"
    ];

    # The set a NixOS box holds: podman's default set plus three. Without
    # CAP_SYS_ADMIN and CAP_SYS_PTRACE, systemd in the box starts sandboxed
    # units unsandboxed or not at all. The box's init sets its own address
    # with CAP_NET_ADMIN and fails to start without it; the user namespace
    # limits it to the box's own network. The isolation check fails a box
    # whose bounding set holds anything else.
    keptCapabilities =
      lib'.podCapabilities
      ++ [
        "CAP_SYS_ADMIN"
        "CAP_SYS_PTRACE"
        "CAP_NET_ADMIN"
      ];

    # The calls podman's seccomp profile refuses on purpose. Calls it lacks
    # only because they are newer than the profile stay open: nspawn answers a
    # filtered call with EPERM, and a caller that falls back from ENOSYS stops
    # on EPERM instead.
    refusedSystemCalls = [
      "add_key"
      "io_pgetevents"
      "io_uring_enter"
      "io_uring_register"
      "io_uring_setup"
      "kcmp"
      "migrate_pages"
      "move_pages"
      "request_key"
      "userfaultfd"
      "vmsplice"
    ];

    # The sandbox directives every unit in a NixOS box's `confine` starts
    # from. The confinement hook sets each at `mkDefault` priority: a value
    # the service's NixOS module or the box sets replaces the baseline's
    # value for that directive. A box that has to override its module's value
    # uses `mkForce`.
    unitHardening = {
      CapabilityBoundingSet = "";
      DeviceAllow = "";
      LockPersonality = true;
      MemoryDenyWriteExecute = true;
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
      ProtectSystem = "strict";
      RemoveIPC = true;
      RestrictAddressFamilies = ["AF_UNIX" "AF_INET" "AF_INET6"];
      RestrictNamespaces = true;
      RestrictRealtime = true;
      RestrictSUIDSGID = true;
      SystemCallArchitectures = "native";
      SystemCallFilter = ["@system-service" "~@privileged" "~@resources"];
      UMask = "0077";
    };
  };
}
