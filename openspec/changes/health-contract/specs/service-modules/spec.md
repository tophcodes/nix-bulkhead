## ADDED Requirements

### Requirement: The declaration carries the service's health
`flake.services.<name>.health` SHALL carry a service's health as the service declares it, and the runtime SHALL accept fields an importing flake adds to it or to an endpoint. The runtime SHALL watch no service on a running host. A service outside a box MAY leave `health` null.

#### Scenario: A fleet probes its services
- **WHEN** an importing flake reads `flake.services.notes.health.endpoints`
- **THEN** it gets the path and the status codes of each endpoint by port name, and derives its probes and alerts from them

#### Scenario: A fleet adds a field
- **WHEN** an importing flake declares `health.endpoints.<port>.unprobed` in `flake.services`
- **THEN** a box sets that field next to `path`
