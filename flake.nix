{
  description = "Thoughtfull Systems nixfiles";
  nixConfig = {
    extra-substituters = [
      "https://cache.numtide.com"
      "https://codex-desktop-linux.cachix.org"
      "https://devenv.cachix.org"
    ];
    extra-trusted-public-keys = [
      "codex-desktop-linux.cachix.org-1:nX/xy6AdK9hQE24A8ALGjkCKj2ObFmcnemiL5Cid4nk="
      "devenv.cachix.org-1:w1cLUi8dv3hnoSPGAuibQv+f9TZLr6cv/Hm9XgU50cw="
      "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
    ];
  };
  inputs = {
    agenix.url = "github:ryantm/agenix";
    claude-desktop.url = "github:aaddrick/claude-desktop-debian";
    codex-desktop.url = "github:ilysenko/codex-desktop-linux";
    commonplace = {
      inputs.nixpkgs.follows = "nixpkgs";
      url = "github:thoughtfull-systems/commonplace";
    };
    devenv.url = "github:cachix/devenv/latest";
    disko.url = "github:nix-community/disko";
    flake-utils.url = "github:numtide/flake-utils";
    impermanence.url = "github:nix-community/impermanence";
    kryptonix = {
      inputs.nixpkgs.follows = "nixpkgs";
      url = "github:technosophist/kryptonix";
    };
    llm-agents.url = "github:numtide/llm-agents.nix";
    nixos-hardware.url = "github:NixOS/nixos-hardware";
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    systems.url = "github:nix-systems/default";
    treefmt-nix.url = "github:numtide/treefmt-nix";
    unstable.url = "github:NixOS/nixpkgs/nixos-unstable";
    zibaldone = {
      inputs.nixpkgs.follows = "nixpkgs";
      url = "github:thoughtfull-systems/Zibaldone";
    };
  };
  outputs =
    inputs@{
      self,
      devenv,
      nixpkgs,
      ...
    }:
    let
      # Import custom lib functions
      customLib = import ./lib.nix self;
      # Extend nixpkgs lib with thoughtfull namespace
      lib = nixpkgs.lib.extend (
        _final: _prev: {
          thoughtfull = {
            inherit (customLib)
              dirFiles
              dirPaths
              githubKeys
              types
              ;
          };
        }
      );
      inherit (customLib) forEachSystem;
    in
    {
      checks = import ./tests.nix self;
      emacsPackages = import ./emacsPackages.nix self;
      inherit lib;
      nixosConfigurations = import ./nixosConfigurations.nix self;
      nixosModules.default = import ./nixosModules/default.nix;
      overlays = import ./overlays.nix self;
      packages = forEachSystem (
        system:
        let
          pkgs = import nixpkgs {
            config.allowUnfree = true;
            inherit system;
            overlays = [ self.overlays.thoughtfull ];
          };
        in
        {
          inherit (pkgs.thoughtfull)
            attach-yubikey
            brightness
            detach-yubikey
            dictation
            mic
            nixfiles
            options-doc
            pins
            power-menu
            run-vm
            speaker
            ssh-askpass
            theme-toggle
            uns
            usb-menu
            waybar-audio
            waybar-displays
            waybar-network
            waybar-weather
            waybar-yubikey
            yubikey-totp
            ;
        }
      );
      devShells = forEachSystem (
        system:
        let
          pkgs = import nixpkgs { inherit system; };
        in
        {
          default = devenv.lib.mkShell {
            inherit inputs pkgs;
            modules = [ ./devenv.nix ];
          };
        }
      );
    };
}
