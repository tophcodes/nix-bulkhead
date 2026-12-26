# Design

## Context

`test.script` states what a check verifies beyond the fence. It is Python for the NixOS test driver, so nothing outside the check can read an endpoint out of it. The probe and the alert on a running host need the same fact, the endpoint, as data.

## Goals / Non-Goals

**Goals:**

- One declaration that the box check and the importing flake's monitoring both read.
- A box without that declaration, and without a reason, fails evaluation.

**Non-Goals:**

- Health checks that take a service out of its proxy. A wrong path would then turn a working service off.
- Replacing `test.script`, which covers what a status code does not show.

## Decisions

### Endpoints are keyed by port name

`health.endpoints.<port> = { path; status; untested; }`. A box may run several programs behind several ports, and one endpoint per box would leave the others unwatched. The key refers to `ports`, so a port number stands in one place, and evaluation fails on a key `ports` does not list.

Alternative: one `path` and `port` per box. Rejected, because a pod of nine applications would vouch for one of them.

### `none` takes the reason

`health.none` holds a sentence. A box with neither endpoints nor a reason fails an assertion of its host, as an undefined `size` does. The box check evaluates the same assertions, so it fails too.

Alternative: a default of "no health", with a warning. Rejected, because a warning passes a deploy.

### A pod with stand-ins has no VM proof

`test.containers` replaces containers of a pod in its check, because the real ones cannot run there: a missing USB device, an empty store. The endpoint then answers from the stand-in, or fails although the service is fine. Neither says anything about the image a host runs. bulkhead cannot tell which container serves which port, so the rule covers the whole pod: each endpoint of a pod with `test.containers` states `untested`, or evaluation fails. The check prints the reason and skips the request. The endpoint stays in `flake.services`, so an importing flake probes it on the running host, which is then the only proof.

Any other box may state `untested` too, for a service that answers only with internet access or with its data.

Alternative: request the stand-in anyway. Rejected, because a passing check would read as proof that the image starts.

Alternative: refuse `health.endpoints` on such a pod. Rejected, because the running host still answers there and has to be watched.

### The request looks like the proxy's

The check sends the request from the proxy's user to the box's address, with the `Host`, `X-Forwarded-Host` and `X-Forwarded-Proto` of the route that leads to the port. A server that builds its answers from its public name refuses any other. Redirects are not followed: a login page behind one answers 200 whatever state the service is in.

### Two answers, 10 seconds apart

The endpoint has 300 seconds to answer and has to answer again 10 seconds later. A program that crashes a second after its start and restarts answers in between.

## Risks / Trade-offs

- [The update breaks importing flakes] → Evaluation names every box without `health` and the two forms it takes.
- [An endpoint answers although the service is broken, such as a static page] → `test.script` covers what the endpoint does not show.
- [A crash loop with a period close to 10 seconds passes] → The monitoring of the importing flake sees it on the running host.

## Migration Plan

1. In the importing flake, declare `health` on every box.
2. Update bulkhead in the same commit. An older bulkhead rejects the unknown field, a newer one rejects its absence.
3. Rollback: revert both.
