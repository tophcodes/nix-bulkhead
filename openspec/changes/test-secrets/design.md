# Design

## Context

See proposal.md for the motivation. A box's `credentials.<id>` is
`{ file; generator; uid; test; }`. The box module lists it in
`bulkhead.secrets` as `box-<service>-<id>` with `file` and `generator`, and
the agenix-rekey adapter turns each entry into `age.secrets.<name>` with
`rekeyFile`, `generator`, `owner`, `group` and `mode`. The postgres box of
`examples/shared-postgres` declares a credential per client with the
client's own `db-password` declaration, so both boxes name the same file.

On the test host, `checks.nix` points `bulkhead.secretPath` at
`/run/box-secrets/<name>` and writes each file with a tmpfiles rule: the
credential's `test` value, or `test-credential@example.org`.

### What agenix-rekey offers at build time

agenix-rekey (oddlama/agenix-rekey, read at 8b9c179) has three parts:

- **Generators.** `age.secrets.<name>.generator.script` is a name from
  `age.generators` or a function of `{ secret, lib, pkgs, file, name, deps,
  decrypt, ... }` that returns a shell script printing the secret to
  stdout. The defaults in its NixOS module are one line each: `alnum` runs
  `pwgen -s 48 1`, `base64` and `hex` run `openssl rand`, `passphrase` runs
  `xkcdpass`, `dhparams` runs `openssl dhparam 4096`, and `ssh-ed25519` runs
  `ssh-keygen` with a comment built from the host's name. A script without
  `deps` and `decrypt` needs only `pkgs`, and runs in a build sandbox.
- **`agenix generate`.** An app that runs the scripts outside any sandbox,
  as the calling user, compares file times to decide what to regenerate,
  encrypts to the master identities, writes the `.age` file into the
  working tree and can `git add` it. A Nix build has no working tree and no
  master identity, so this part does not run there.
- **`agenix rekey`.** An app that decrypts each `rekeyFile` with a master
  identity, often a YubiKey, and encrypts it to the host's public key into
  a cache directory or a local storage path. Its `derivation` storage mode
  copies those prepared files into the store and fails when one is missing.
  None of it produces a secret inside a build.

bulkhead reuses the generator contract: the same scripts, called with the
same arguments. It does not depend on agenix-rekey: the box module passes
`generator` through as data, and agenix-rekey's module is not loaded on the
test host.

## Goals / Non-Goals

**Goals:**

- A box check exercises the path a credential takes on a real host:
  generated value, encryption, decryption by agenix, owner and mode from
  the adapter, the box reading it.
- Two boxes that name one credential file get one value.
- The test identity decrypts nothing outside the checks.

**Non-Goals:**

- Testing agenix-rekey's `generate` and `rekey` apps.
- Secret backends other than agenix in the checks.
- Generators that read other secrets (`dependencies`).

## Decisions

### A test-only identity in the repository

`flake-module/test-only-age-identity.txt` holds one X25519 identity from
`age-keygen`, under a header:

```
# TEST ONLY. bulkhead's VM checks encrypt the credentials they generate
# to this identity and decrypt them inside the test VM. It is public on
# purpose. Never encrypt a real secret to it, and never add it to a host.
```

The check module refers to the file by path; `age-keygen -y` derives the
recipient in each generation derivation. No module outside `checks.nix`
names the file.

Alternative: a fresh identity per build. agenix needs the identity in the
VM before the units start, and a build-time identity means one more
derivation in the closure of every check for the same result.

### One derivation per credential file

`checks.nix` groups the test host's `bulkhead.secrets` by `file` and builds
one derivation per file:

```
( <script> ) | age -r "$(age-keygen -y ${identity})" -o "$out"
```

`<script>` is, in this order of precedence: `printf %s <test value>` when a
credential with this file has a `test` value; the generator's script; or
`printf %s test-credential@example.org`. The plaintext stays in the build
sandbox; only the encrypted file reaches the store. The output is random,
and Nix keeps it until the derivation changes, so reruns of one check see
the same value.

A generator named by a string comes from `bulkhead.checks.generators`. Its
default holds `alnum`, `base64`, `hex` and `passphrase` with the same
commands as agenix-rekey's defaults. The default leaves out `dhparams`,
which takes minutes per build, and `ssh-ed25519`, whose comment needs a
host name that a check does not have. An importing flake that needs either
adds it to `bulkhead.checks.generators`. A fleet with its own generators
sets the option from a host, for example
`self.nixosConfigurations.<host>.config.age.generators`. A function script
is called with `pkgs`, `lib`, `name`, `file` and `secret`; `deps` and
`decrypt` throw. A credential whose generator declares `dependencies`
fails the check's evaluation, naming the credential and suggesting a
`test` value.

### agenix and the adapter on the test host

The test host imports agenix's NixOS module, the `bulkhead-agenix-rekey`
adapter and inert declarations of agenix-rekey's `rekeyFile` and
`generator`, as the example host does. It sets
`age.secrets.<name>.file` to the derivation of the secret's file and
`age.identityPaths` to the identity's store path. agenix decrypts at
activation, before any box unit starts, to `/run/agenix/<name>` with the
adapter's owner, group and mode. The tmpfiles rules for credentials go.

bulkhead's flake takes `agenix` as an input, its `nixpkgs` following
bulkhead's, and `flake.nix` hands its NixOS module to the check module, so
an importing flake adds no input for the checks. An importing flake that
pins agenix itself points bulkhead's input at its own with
`inputs.bulkhead.inputs.agenix.follows = "agenix"`.

Alternatives: the importing flake passes agenix's module through
`bulkhead.checks.hostModules`, which ties every fleet's checks to agenix
whether it uses it or not, and puts the wiring into each fleet. A oneshot
that runs `age -d` reproduces agenix and proves nothing about it.

### The end-to-end test

linkding's `test.script` (from `service-tests`) gains:

```python
env = "set -a; . /run/linkding-env/env; set +a"
psql = f"{pg}/bin/psql -h {boxes['postgres'].address} -p {boxes['postgres'].ports['postgres']} -U linkding -d linkding -tAc 'select 1'"
box.succeed(f'{env}; PGPASSWORD="$LD_DB_PASSWORD" {psql}')
box.fail(f'PGPASSWORD=wrong {psql}')
assert len(box.succeed(f'{env}; printf %s "$LD_DB_PASSWORD"')) == 48
```

`pg` is `pkgs.postgresql` from the snippet's Nix arguments. The first call
proves linkding's credential, decrypted by agenix in the linkding box,
matches the role password `postgresql-setup` set from its credential in the
postgres box. The last line proves the value came from `alnum`.

### GitGuardian

ggshield reads `.gitguardian.yaml` at the repository root. Its version 2
format lists paths to skip under `secret.ignored_paths` (glob patterns) and
single findings under `secret.ignored_matches` (the SHA256 of the
occurrence that ggshield prints, or the secret itself, with an optional
`name`). Source: <https://docs.gitguardian.com/ggshield-docs/configuration>.

```yaml
version: 2
secret:
  # bulkhead's test-only age identity; see the header of the file.
  ignored_paths:
    - flake-module/test-only-age-identity.txt
```

`ignored_paths` keeps the identity itself out of the configuration file.
`ignored_matches` would need the SHA256 of the finding, which exists only
once ggshield has scanned the committed file. The GitHub app may raise the
identity once regardless; a maintainer then marks that first finding in the
GitGuardian dashboard as a test secret.

## Risks / Trade-offs

- [The GitHub app ignores the file] → GitGuardian documents
  `.gitguardian.yaml` for ggshield, its CLI, IDE and CI integrations. Its
  documentation of the GitHub app's checks does not say whether they read
  the file. Mitigation: a task resolves the first finding in the dashboard
  as a test credential.
- [Someone encrypts a real secret to the test recipient] → The header says
  not to, and no module outside the checks names the identity.
- [An importing fleet's generator needs the network or a secret] → Its
  check fails in the sandbox. The credential gets a `test` value.
- [The checks pull agenix into every importing flake's lock] → One more
  input, whose `nixpkgs` follows bulkhead's; an importing flake can point
  it at its own agenix with `follows`.
