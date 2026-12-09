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

# format all files
fmt:
    nix fmt

# everything CI checks
check:
    nix flake check
