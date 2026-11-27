#!/usr/bin/env nu

use std/help

export-env {
    $env.config.table.mode = "single"
}

module setup {

}; use setup;

module info {

    export def os [] { open /etc/os-release | grep PRETTY_NAME | parse "{_}=\"{name}\"" | get name | first };
    export def kernel [] { uname | $"($in.kernel-name) ($in.kernel-release) ($in.operating-system)" };
    export def shell [] { $"($env.SHELL | path basename) (run-external $env.SHELL "--version")" }
    export def "generation count" [] { nh os info --json | from json | get generations | length }
    export def updates [] { tack look | lines | where { is-not-empty } | where { $in =~ "->" } }
    export def files [] { cd $env.NH_FLAKE; git status --short | lines }

}; use info;

# Developer tooling to work with the nixnites flake (https://github.com/thomasgoulet/nixnites)
def "main" [] {

    let user_info = $"(whoami)@(hostname) using ($env.SHELL | path basename)"
    let updates = (info updates);
    let updates_text = $"(ansi green) run `nites update`(ansi reset)\n\t($updates | str join "\n\t")";
    let files = (info files);
    let files_text = $"($files | length) uncommitted changes in ($env.NH_FLAKE) \n\t($files | str join "\n\t")"

    print $"
(ansi blue)       ▀▀       (ansi yellow)       ▀▀  ██               
(ansi blue) ████▄ ██  ██ ██(ansi yellow) ████▄ ██ ▀██▀▀ ▄█▀█▄ ▄█▀▀▀ 
(ansi blue) ██ ██ ██   ███ (ansi yellow) ██ ██ ██  ██   ██▄█▀ ▀███▄ 
(ansi blue) ██ ██ ██▄ ██ ██(ansi yellow) ██ ██ ██▄ ██   ▀█▄▄▄ ▄▄▄█▀ (ansi reset)

    ($user_info)
    on (info os) - (info kernel)
    up since (sys host | get boot_time | format date "%A at %H:%M:%S")

    (nix-store --query --requisites /run/current-system | lines | length) packages
    (info generation count) generations (if (info generation count) > 4 {$" (ansi red)run `nites clean`(ansi reset)"})

    ($updates | length) updates available (if ($updates | length) > 0 { $updates_text })

    (if ($files | length) > 0 { $files_text } else { "no pending changes in flake" })
"

}

# Builds the flake and displays the diff
#
# Use after modifying your flake to validate the build and preview the changes.
# Run `nites apply` afterwards to switch to the new generation.
# 
# This command wraps `nh os test --dry --diff full --hostname $NH_HOST`.
def "main build" [
    ...rest  # Extra flags to pass to `nh os test`
] {
    git add -N .;
    nh os test --dry --diff full --hostname $env.NH_HOST ...$rest;
}

# Builds and activates flake
#
# Use after modifying your flake to apply pending changes to your system.
# Run `nites plan` to preview the changes.
# 
# This command wraps `nh os switch --diff full --hostname $NH_HOST`.
def "main apply" [
    ...rest  # Extra flags to pass to `nh os switch`
] {
    git add -N .;
    nh os switch --diff full --hostname $env.NH_HOST ...$rest;
}

# Check for available updates to flake inputs
#
# Use to check for available update for inputs of the flake.
# Inputs are stored in the `.tack` folder and can be managed via the `pins.toml` file.
# Run `nites update` to update all inputs.
#
# This command wraps `tack look -v`.
def "main look" [] {
    tack look -v;
}

# Updates inputs of the flake
#
# Use to update inputs of the flake.
# Inputs are stored in the `.tack` folder and can be managed via the `pins.toml` file.
# Run `nites look` to check for pending updates.
# 
# This command wraps `tack update`.
def "main update" [
    input?: string  # You can specify a specific input or group to update
] {
    if ($input == null) {
        return (tack update);
    }
    tack update $input;
}

# Activates a generation of your choosing from the ones still stored in the nix store.
#
# Use after applying a build which breaks something or to revert to a previous generation.
# Run without providing a generation to list the available generations.
# When switching to a generation, other generations are kept until they are cleaned (`nites clean`).
# 
# This command wraps `nh os rollback`. You can pass extra flags to `nh` as arguments to this command.
def "main rollback" [
    generation?: string  # Generation to switch to. Run without providing a value to list the available generations.
    ...rest  # Extra flags for `nh`
] {
    if ($generation == null) {
        return (
            nh os info --json
            | from json
            | get generations
            | select number date running closureSize
            | rename generation date active size
            | update date { into datetime }
        );
    } else {
        nh os rollback --to $generation --diff full ...$rest;
    }
}

# Checks if the flake evaluates without building it
#
# Use to validate syntax before building or activating the flake.
#
# This command wraps `nix flake check`.
def "main check" [] {
    git add -N .;
    cd $env.NH_FLAKE;
    nix flake check;
}

# Search nixpkgs, nixos options or home-manager options
#
# Use to find possible configuration values quickly.
# Queries the nixos-unstable channel when searching for packages.
# Run `nites try <package>` to create a shell with the package temporarily installed.
#
# This command wraps `nh search packages -l 10`.
def "main search" [
    query: string  # Search query
    --options (-o)  # Query nixos and home-manager options instead
] {
    if ($options) {
        return (nh search options $query -l 10);
    }
    nh search packages $query -l 10;
}

# Spawns a shell with the specified packages available in $PATH
#
# Use to test packages or temporarily install them without polluting the system.
# Packages are installed from the flake's version of nixpkgs.
# Run `nites search <query>` to find packages.
#
# This command wraps `nix-shell --command $SHELL -p <packages>`
def "main try" [
    ...packages: string  # Packages to temporary install in the shell
] {
    if ($packages | is-empty) {
        error make "Specify at least one package"
    }

    let pkgs = ($packages | str join ":")

    with-env {
        NIX_SHELL: true
        NIX_PACKAGES: $pkgs
        ESCAPE_MODE: $pkgs
    } {
        nix-shell --command $env.SHELL -p ...$packages;
    }
}

# Garbage collect the nix store
#
# Use to clean the system of older generations and derivations.
# Keeps generations younger than 2 days.
# Keeps at least one garbage collection root per project.
#
# This command wraps `nh clean all -keep-since 2days --keep-one --optimise --ask`
def "main clean" [] {
    nh clean all --keep-since 2day --keep-one --optimise --ask
}

# Call the `nh` binary pinned by this tool (https://github.com/nix-community/nh#usage)
def --wrapped "main nh" [...rest] {
    nh ...$rest
}

# Call the `tack` binary pinned by this tool (https://docs.manic.systems/tack/)
def --wrapped "main tack" [...rest] {
    tack ...$rest
}
