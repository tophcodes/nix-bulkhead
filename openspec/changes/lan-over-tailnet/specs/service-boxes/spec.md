# Spec Delta

## ADDED Requirements

### Requirement: LAN ports answer on the tailnet where the service says so
With `lan.tailnet`, the host SHALL forward each port of `lan` at its own tailnet address to the same box port, for connections that arrive on its tailnet interface only. Without it, a `lan` port SHALL NOT answer at the tailnet address. A host that declares no tailnet address SHALL fail evaluation when it runs such a service.

#### Scenario: A laptop on the tailnet
- **WHEN** a service sets `lan.tailnet` with `ports."22" = "ssh"` and a tailnet device connects to port 22 of the host's tailnet address
- **THEN** the connection reaches the box port `ssh`

#### Scenario: The tailnet address from the house network
- **WHEN** a device in the house network sends to the host's tailnet address on that port
- **THEN** the host does not forward the connection to the box

### Requirement: The checks dial every LAN port
The check of a box SHALL connect to each of its `lan` ports from a device behind each interface the port names, and SHALL fail when one does not answer or when a device behind another interface gets a connection.

#### Scenario: A forwarding rule is missing
- **WHEN** a change drops the rule that forwards a `lan` port
- **THEN** the check of that box fails
