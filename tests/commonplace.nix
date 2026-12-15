# Lightweight nix eval check (not a nixosTest/VM boot) for commonplace.nix:
# the package is installed, its library persisted, it handles commonplace:
# links, and sway binds a quick capture key when enabled.
{ self, nixpkgs, ... }:
let
  inherit (nixpkgs) lib;
  inherit (self.inputs.nixpkgs.lib) nixosSystem;

  impermanenceStub =
    { lib, ... }:
    {
      options.thoughtfull.impermanence.user.directories = lib.mkOption {
        type = lib.types.listOf lib.types.anything;
        default = [ ];
      };
    };

  mkEval =
    extraModule:
    nixosSystem {
      system = nixpkgs.stdenv.hostPlatform.system;
      lib = self.lib;
      modules = [
        { nixpkgs.overlays = [ self.inputs.commonplace.overlays.default ]; }
        ../nixosModules/commonplace.nix
        impermanenceStub
        extraModule
      ];
    };

  enabled = mkEval { thoughtfull.programs.commonplace.enable = true; };
  disabled = mkEval { };
  withSway = mkEval {
    programs.sway.enable = true;
    thoughtfull.programs.commonplace.enable = true;
  };
  swayConf = eval: eval.config.environment.etc."sway/config.d/commonplace.conf" or null;
  userDirs = enabled.config.thoughtfull.impermanence.user.directories;
  hasCommonplace =
    eval: lib.any (p: (p.pname or "") == "commonplace") eval.config.environment.systemPackages;

  checks = [
    {
      name = "enabled: commonplace is installed";
      ok = hasCommonplace enabled;
    }
    {
      name = "enabled: commonplace library is persisted private (0700)";
      ok = lib.elem {
        directory = ".local/share/commonplace-next";
        mode = "0700";
      } userDirs;
    }
    {
      name = "enabled: old commonplace library is still persisted";
      ok = lib.elem ".local/share/commonplace" userDirs;
    }
    {
      name = "enabled: commonplace handles commonplace: links";
      ok =
        enabled.config.xdg.mime.defaultApplications."x-scheme-handler/commonplace" or null
        == "systems.thoughtfull.CommonplaceNext.desktop";
    }
    {
      name = "enabled with sway: $mod+c opens quick capture in a floating window";
      ok =
        swayConf withSway != null
        &&
          lib.splitString "\n" (builtins.readFile (swayConf withSway).source) == [
            "bindsym $mod+c exec commonplace capture"
            ''for_window [app_id="systems.thoughtfull.CommonplaceNext" title="^Quick capture$"] floating enable''
            ""
          ];
    }
    {
      name = "enabled without sway: no sway config";
      ok = swayConf enabled == null;
    }
    {
      name = "disabled: commonplace is not installed";
      ok = !hasCommonplace disabled;
    }
  ];

  failed = builtins.filter (c: !c.ok) checks;
in
if failed != [ ] then
  throw ''
    commonplace test failed:
    ${builtins.concatStringsSep "\n" (map (c: "  - ${c.name}") failed)}
  ''
else
  nixpkgs.runCommand "commonplace-test" { } "touch $out"
