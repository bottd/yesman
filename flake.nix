{
  description = "Yesman: unconditional praise when Claude tries to stop (Claude Code plugin)";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-25.11";
    flake-utils.url = "github:numtide/flake-utils";
    treefmt-nix.url = "github:numtide/treefmt-nix";
    pre-commit-hooks.url = "github:cachix/pre-commit-hooks.nix";
  };

  outputs =
    { nixpkgs
    , flake-utils
    , treefmt-nix
    , pre-commit-hooks
    , ...
    }:
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = import nixpkgs {
          inherit system;
        };

        treefmtEval = treefmt-nix.lib.evalModule pkgs {
          projectRootFile = "flake.nix";

          # .envrc is a direnv script, not standalone shell.
          settings.global.excludes = [
            ".envrc"
          ];

          programs = {
            nixpkgs-fmt.enable = true; # *.nix
            shfmt.enable = true; # *.sh
            shellcheck.enable = true; # *.sh
            prettier = {
              enable = true;
              includes = [ "*.md" ];
            };
          };
        };

        pre-commit-check = pre-commit-hooks.lib.${system}.run {
          src = ./.;
          hooks = {
            treefmt = {
              enable = true;
              package = treefmtEval.config.build.wrapper;
            };
          };
        };
      in
      {
        formatter = treefmtEval.config.build.wrapper;

        checks = {
          formatting = treefmtEval.config.build.check ./.;
          inherit pre-commit-check;
        };

        devShells.default = pkgs.mkShell {
          name = "yesman";

          inherit (pre-commit-check) shellHook;

          packages = with pkgs; [
            bash
            jq
            nodejs # assets/src/build.js
            pnpm # installs takumi for assets/src/card.mjs
            shellcheck
            shfmt
            treefmtEval.config.build.wrapper
          ];
        };
      }
    );
}
