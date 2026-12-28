# Tasks

- [x] 1.1 Dial every `lan` port in the box checks and the fence check; verify that `checks.x86_64-linux.fence` fails when the forwarding rule is missing.
- [x] 1.2 Add `lan.tailnet` and `bulkhead.tailnetInterface`; verify that `checks.x86_64-linux.fence` passes with a fixture that sets it, and that the example host's rules for other services are unchanged.
