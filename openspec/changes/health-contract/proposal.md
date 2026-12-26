# Proposal

## Why

A box check proves that a box boots, keeps its files in its own IDs and opens its ports. It accepts a program that opens its port and then fails every request. An importing flake that watches its services on the running hosts keeps a second list of URLs, and a service missing from that list goes unwatched without a word. The declaration of a service has no field for what "works" means.

## What Changes

- **BREAKING**: every box declares `health`: the HTTP endpoints that answer while the service works (`health.endpoints.<port>`), or the reason it has none (`health.none`). A host that runs a box with neither fails evaluation.
- The box check requests each endpoint as the proxy's user and fails when it does not answer with one of its status codes.
- An endpoint the check cannot vouch for states why in `untested`. A pod with `test.containers` has to state it, because a stand-in answers in place of its real containers.
- An importing flake reads `flake.services.<name>.health` and may add fields to it, for its own probes and alerts.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `service-boxes`: new requirements state that a box declares its health and that its check requests it.
- `service-modules`: a new requirement states that the declaration of a service carries its health for the importing flake to read.

## Impact

- Importing flakes add `health` to every box when they update bulkhead.
- Each box check takes at least 10 seconds longer per endpoint.
- The fixtures and the boxes of `examples/shared-postgres` declare `health`.

## Out of scope

- Probes and alerts on a running host. bulkhead runs neither.
- Endpoints that speak another protocol than HTTP. `test.script` covers those in the check.
