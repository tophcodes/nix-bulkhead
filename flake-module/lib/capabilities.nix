# The capabilities and system calls a box keeps, under `config.bulkhead.lib`.
{
  config,
  lib,
  ...
}: let
  lib' = config.bulkhead.lib;
in {
  config.bulkhead.lib = {
    # systemd-nspawn's default capability set (measured on nspawn 260), to
    # which it adds CAP_NET_ADMIN for a container with a network of its own.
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

    # What a NixOS container drops of nspawn's default set: all it does not
    # keep.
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

    # The set a NixOS box holds: podman's default set, plus CAP_SYS_ADMIN and
    # CAP_SYS_PTRACE, without which systemd in the box starts sandboxed units
    # unsandboxed or not at all, and CAP_NET_ADMIN. The box's init sets its
    # own address with it and fails to start without it; the user namespace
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
  };
}
