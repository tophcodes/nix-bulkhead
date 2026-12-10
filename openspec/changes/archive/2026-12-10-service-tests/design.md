# Design

## Context

See proposal.md for the motivation. `checks.nix` builds one NixOS VM test
per box with `pkgs.testers.runNixOSTest`. Its test host imports the box
under test, the targets of the box's direct edges, the targets of its edges
through the proxy when `bulkhead.checks.proxy` is set, and the stranger box.
The test script is `checks.py`, prefixed with `PARAMS`, the store path of a
JSON file that holds the boxes as the host's `bulkhead.boxes` describes
them, their ports, their host addresses and the store paths of the probe
tools.

`checks.py` already has the parts a snippet needs: `run_in(name)` builds
the command prefix that runs a program in a box (a unit of the box's PID 1
through `systemd-run -M` for a NixOS box, the probe container in the pod's
namespace and ID range for a pod), `in_box` and `inbox` wrap it, and
`connects` tries a TCP connection.

The word `test` has three meanings in a declaration today: a NixOS box's
`test` is a module the box takes in its check, a pod's `test` returns
containers that replace the pod's in its check, and a credential's `test`
is the value the check writes in place of the secret.

## Goals / Non-Goals

**Goals:**

- A service author states in the service's declaration what the check
  verifies beyond the fence, with the tools of a NixOS VM test.
- The snippet reaches every box the check boots and the proxy's view.
- An importing flake declares snippets for its own services the same way.

**Non-Goals:**

- Booting boxes a check does not boot today, such as the boxes that reach
  the box under test. A field `test.peers` for such boxes waits until a
  concrete test needs it. Today linkding's check covers its edge to
  postgres from the source side.
- A test language defined by bulkhead. The snippet is driver Python.
- Tests for native services or proxied runtimes.

## Decisions

### `test` becomes an attribute set

```nix
test = {
  box = { ... };            # NixOS box: module the box takes in its check
  containers = { pkgs, edges }: { ... };  # pod: containers that replace the pod's
  script = "...";           # Python, or a function returning it
  timeout = 600;            # seconds for the whole snippet
};
```

One name groups what a declaration changes or adds for its check. The
credential's `test` stays a value; it sits one level down, under
`credentials.<id>`, and means the same thing: what the check uses in place
of the real one.

The rename breaks every importing flake that sets `test`, and costs each
one edit; the migration plan names it.

Alternatives: a flat `testScript` next to `test` breaks nothing and leaves
a fourth field whose name says "test" with a fourth meaning. A module type
that accepts both the old and the new form cannot tell a NixOS module that
happens to set `script` from the new set.

### The snippet is driver Python with handles

`test.script` is a string, or a function of `{ pkgs, ports, edges }` that
returns one, so a snippet names store paths and the box's port numbers from
Nix. The box module renders it and puts it into the host option
`bulkhead.boxes.<name>.test` with its timeout; `checks.nix` writes it to a
file in the store and passes the path in `PARAMS`.

`checks.py` compiles the file with the box's name as its file name, so a
traceback points at the snippet, and runs it with `exec` in a namespace
that holds:

| name | what it is |
|---|---|
| `host` | the driver's machine object of the test host |
| `box` | the handle of the box under test |
| `boxes` | a dict of handles by service name, for every box the check boots |
| `as_proxy(cmd)` | runs `cmd` on the host as `bulkhead.proxy.user` and returns its output |
| `subtest` | the driver's `subtest`, for a snippet that names its steps |

A handle has `name`, `address`, `host_address` and `ports` (port name to
number), and these methods, each with the driver's semantics:

- `succeed(cmd, container=None)`, `fail(cmd, container=None)`,
  `execute(cmd, container=None)`: run `cmd` through `sh -c` in the box.
  For a NixOS box that is a unit of the box's PID 1, as root in the box,
  with `/run/current-system/sw/bin` on the path. For a pod it is the probe
  container, or with `container` set, `podman exec` in that container of
  the pod.
- `wait_until_succeeds(cmd, timeout=300, container=None)`.
- `wait_for_unit(unit)`: NixOS boxes only.
- `connects(target, port)`: whether the box opens a TCP connection to the
  named port of the handle `target`.

`boxes["name"]` for a box the check did not boot raises a `KeyError` that
lists the boxes it booted.

Alternatives: a shell snippet per check runs in one place, the box, and
cannot ask the proxy or a peer. A Python snippet indented into the test
script breaks on its own indentation and reports errors at the test
script's line numbers.

### The snippet runs last

The isolation subtests run first and the snippet after them, inside
`with subtest(f"{box} works")`. A box that fails its fence check fails
there, before its own test can pass or fail for an unrelated reason. With
`fence-checks`, the snippet runs at the end of `box.py`.

### One budget per snippet

The driver has a global timeout of one hour per test and a 900-second
default per command. A snippet gets `test.timeout` seconds, 600 by default.
Each handle method passes the time left as the driver's `timeout`, capped by
its own argument, and raises once the budget is spent. A snippet that calls
`host` directly bypasses the budget and stays under the driver's limits.

Alternative: `signal.alarm` around `exec`. The driver runs QEMU's console
and its log readers in threads, and an exception raised by a signal handler
in the middle of a driver call leaves its state open.

### Positive edges at the protocol

The check opens a TCP connection along each declared edge. A snippet shows
the edge carries what the service needs. For linkding:

```nix
test.script = ''
  box.wait_for_unit("linkding.service")
  as_proxy(f"curl -fsS -o /dev/null http://{box.address}:{box.ports['http']}/login/")
  owner = boxes["postgres"].succeed(
      "runuser -u postgres -- psql -d linkding -tAc "
      "\"select tableowner from pg_tables where tablename = 'bookmarks_bookmark'\""
  ).strip()
  assert owner == "linkding", owner
'';
```

The table exists and belongs to `linkding` only when linkding logged in to
the postgres box over its edge and ran its migrations.

### An importing flake gets it unchanged

The field belongs to the box wrappers, which an importing flake calls
through `flake.boxes` and `flake.pods`, and the check reads it from the
host option. The handles depend on nothing in this repository's fixtures.

## Risks / Trade-offs

- [A snippet depends on a tool the box lacks] → It fails with "command not
  found" in the check log. NixOS snippets use store paths from `pkgs`; pod
  snippets use `container=` to run in a service's own image.
- [A snippet asserts on the internet] → The VM has none. A snippet that
  needs the internet fails every time; reviewers catch it.
- [The rename breaks importing flakes] → Evaluation fails with the option
  type's error at the old `test`. The migration plan names the rename.
- [Longer checks] → A snippet adds its own runtime, up to its timeout.

## Migration Plan

1. In an importing flake, rename `test = <module>` to `test.box = <module>`
   in `flake.boxes`, and `test = <function>` to `test.containers =
   <function>` in `flake.pods`.
2. Update bulkhead. Rollback: revert the input and the rename.

## Follow-up

- `test.peers`: a service declares extra boxes its check boots, such as the
  boxes that reach it, so postgres's check could run linkding. bulkhead
  adds it once a concrete test needs it.
