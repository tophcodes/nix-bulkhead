## ADDED Requirements

### Requirement: Every box declares its health
A box SHALL declare in `health` either `endpoints`, the HTTP endpoints that answer while its service works, or `none`, the reason it has no such endpoint. The evaluation of a host that runs a box with neither, or with both, SHALL fail naming the box. An endpoint SHALL name a port the box lists in `ports`, a path, and the status codes that count as working, 200 by default.

#### Scenario: A box says nothing about its health
- **WHEN** a host imports a box that declares no `health`
- **THEN** the evaluation of that host fails naming the box and the two forms `health` takes
- **AND** the evaluation of the box's check fails with the same message

#### Scenario: A job without a port
- **WHEN** a box declares `health.none = "a timer runs it once a day and it serves no port"`
- **THEN** its host evaluates, and its check prints the reason

#### Scenario: An endpoint on an unknown port
- **WHEN** a box declares `health.endpoints.admin` and its `ports` list no `admin`
- **THEN** the evaluation of its host fails naming the box and the port

### Requirement: A box check requests the declared endpoints
A box's check SHALL request each endpoint in `health.endpoints` as the proxy's user, with the host name of the route that leads to the port, and SHALL follow no redirect. It SHALL fail when the endpoint does not answer with one of its status codes within 300 seconds, or does not do so again 10 seconds later. It SHALL run these requests after its isolation subtests and before the service's `test.script`.

#### Scenario: A service answers
- **WHEN** linkding declares `/health` and answers it with status 200
- **THEN** `checks.x86_64-linux.box-linkding` passes that request

#### Scenario: An upstream release moves the path
- **WHEN** a box's package answers its declared path with 404
- **THEN** its check fails naming the path, the port, the code it got and the codes it wants

#### Scenario: A program crashes and restarts
- **WHEN** a program answers once and has crashed 10 seconds later
- **THEN** its box's check fails

### Requirement: A stand-in proves no health
A pod that replaces containers in its check with `test.containers` SHALL state in `untested`, on each endpoint, why the check cannot vouch for it, and its host SHALL fail evaluation otherwise. The check SHALL print the reason of an endpoint with `untested` and SHALL NOT request it. Any box MAY state `untested` on an endpoint.

#### Scenario: A pod with a stand-in and no reason
- **WHEN** a pod declares `test.containers` and an endpoint without `untested`
- **THEN** the evaluation of its host fails naming the pod and the endpoint

#### Scenario: The endpoint stays declared
- **WHEN** a pod states `untested` on its endpoint
- **THEN** its check passes without a request
- **AND** `flake.services.<name>.health` still carries the endpoint
