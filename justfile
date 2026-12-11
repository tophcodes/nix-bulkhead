# list recipes
default:
    @just --list

# re-evaluate the example host on every change
dev:
    watchexec -e nix -- just test

# evaluate the example host
test:
    nix build .#checks.x86_64-linux.examples --no-link

# run the isolation VM test of one box, such as `just box box-check-b`
box name:
    nix build .#checks.x86_64-linux.box-{{ name }} -L

# run the fence check over every fixture box
fence:
    nix build .#checks.x86_64-linux.fence -L

# rewrite the example output in examples/shared-postgres/README.md
example-output:
    #!/usr/bin/env bash
    set -euo pipefail
    fragment=$(nix build --no-link --print-out-paths .#checks.x86_64-linux.example-output.fragment)
    updated=$(awk -v fragment="$fragment" '
      /<!-- example-output:end -->/ { skip = 0 }
      !skip { print }
      /<!-- example-output:begin -->/ { while ((getline line < fragment) > 0) print line; skip = 1 }
    ' examples/shared-postgres/README.md)
    printf '%s\n' "$updated" > examples/shared-postgres/README.md

# format all files
fmt:
    nix fmt

# everything CI checks
check:
    nix flake check
