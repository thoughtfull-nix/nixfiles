{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.age.secrets)
    resticEnvironment
    resticPassword
    resticRepository
    resticR2Environment
    ;
  inherit (config.services.restic.thoughtfull)
    enable
    environmentFile
    paths
    passwordFile
    prune
    r2
    repositoryFile
    ;
  inherit (lib)
    concatStringsSep
    escapeShellArg
    genAttrs
    getExe
    mkDefault
    mkEnableOption
    mkIf
    mkOption
    optional
    optionals
    optionalAttrs
    ;
  inherit (lib.types)
    listOf
    nullOr
    path
    str
    ;
  pruneOptions = [
    "--retry-lock 1h"
    "--keep-hourly 24"
    "--keep-daily 7"
    "--keep-weekly 5"
    "--keep-monthly 12"
    "--keep-yearly 75"
    # Allow some unused space to accumulate so pruning repacks less often.
    "--max-unused 20%"
  ];
  defaultR2EnvironmentFile = ../nixosConfigurations/shared/secrets/restic-r2-environment.age;
  r2Repository = {
    # A mandatory EnvironmentFile makes missing credentials fail visibly.
    environmentFile =
      if r2.environmentFile != null then resticR2Environment.path else "/run/agenix/resticR2Environment";
    passwordFile = resticPassword.path;
  };
  # With no paths, the upstream module runs forget --prune without a backup.
  pruneJob = {
    createWrapper = false;
    paths = [ ];
    pruneOpts = pruneOptions;
    timerConfig = {
      OnCalendar = "daily";
      Persistent = true;
    };
  };
  pruneServices = optionals prune.enable [ "restic-backups-prune-r2" ];
  resticServices = [ "restic-backups-default" ] ++ pruneServices;
  restic = getExe config.services.restic.backups.default.package;
  resticDefault = pkgs.writeShellScriptBin "restic-default" ''
    set -e
    backend=r2
    case "''${1-}" in
      --backend)
        backend="''${2-}"
        shift
        if [[ $# -gt 0 ]]; then shift; fi
        ;;
      --backend=*)
        backend="''${1#*=}"
        shift
        ;;
    esac

    unset AWS_SESSION_TOKEN RESTIC_REPOSITORY RESTIC_REPOSITORY_FILE
    set -a
    case "$backend" in
      r2)
        source ${escapeShellArg r2Repository.environmentFile}
        RESTIC_CACHE_DIR=/var/cache/restic-backups-default
        ;;
      s3)
        # Accept common global switches before the command. Other options can
        # follow the command, where Restic parses them.
        args=("$@")
        while true; do
          case "''${1-}" in
            --json|--no-cache|--no-lock|--quiet|-q|-v|-vv|--verbose|--verbose=*) shift ;;
            *) break ;;
          esac
        done
        case "''${1-}" in
          cat|check|diff|dump|find|forget|help|list|ls|mount|prune|restore|snapshots|stats|version|-h|--help) ;;
          *)
            printf 'Use the S3 repository for recovery and retention. Run backups against R2.\n' >&2
            exit 2
            ;;
        esac
        set -- "''${args[@]}"
        source ${escapeShellArg resticEnvironment.path}
        RESTIC_REPOSITORY_FILE=${escapeShellArg resticRepository.path}
        RESTIC_CACHE_DIR=/var/cache/restic-backups-prune
        ;;
      *)
        printf 'Usage: restic-default [--backend r2|s3] [restic arguments...]\n' >&2
        exit 2
        ;;
    esac
    RESTIC_PASSWORD_FILE=${escapeShellArg resticPassword.path}
    PATH=${escapeShellArg config.systemd.services.restic-backups-default.environment.PATH}:$PATH
    exec ${restic} "$@"
  '';
in
{
  config = mkIf enable {
    warnings = optional (r2.environmentFile == null) ''
      Restic needs R2 credentials in nixosConfigurations/shared/secrets/restic-r2-environment.age or
      services.restic.thoughtfull.r2.environmentFile before R2 jobs can run.
    '';
    age.secrets = {
      resticEnvironment.file = environmentFile;
      resticPassword.file = passwordFile;
      resticRepository.file = repositoryFile;
      resticR2Environment = mkIf (r2.environmentFile != null) { file = r2.environmentFile; };
    };
    environment.systemPackages = [ resticDefault ];
    services.restic.backups = {
      default = r2Repository // {
        createWrapper = false;
        exclude = [
          "/persistent/home/**/.cache"
          "/persistent/home/**/Cache"
          "/persistent/home/**/cache"
        ]
        ++ config.services.restic.thoughtfull.exclude;
        extraBackupArgs = [
          "--no-scan"
          "--retry-lock 1h"
        ];
        inherit paths;
        timerConfig = {
          OnCalendar = "hourly";
          Persistent = true;
        };
      };
    }
    // optionalAttrs prune.enable {
      prune-r2 = r2Repository // pruneJob;
    };
    # restic exits 130 when terminated by SIGINT/SIGTERM (e.g. by
    # restic-stop-before-sleep below); don't treat that as a failure.
    systemd.services =
      genAttrs resticServices (_: {
        serviceConfig.SuccessExitStatus = mkDefault [ 130 ];
      })
      // {
        restic-stop-before-sleep = {
          description = "Stop restic before sleep to avoid an orphaned repo lock breaking backups on other hosts";
          before = [ "sleep.target" ];
          wantedBy = [ "sleep.target" ];
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${pkgs.systemd}/bin/systemctl stop ${
              concatStringsSep " " (map (service: "${service}.service") resticServices)
            }";
          };
        };
      };
    thoughtfull.monitoring.services = pruneServices;
  };
  options.services.restic.thoughtfull = {
    enable = mkEnableOption "restic";
    environmentFile = mkOption {
      default = ../nixosConfigurations/shared/secrets/restic-environment.age;
      description = ''
        Age-encrypted credentials for reading and pruning the legacy S3 repository, in the format
        of an EnvironmentFile as described by {manpage}systemd.exec(5).
      '';
      type = nullOr path;
    };
    exclude = mkOption {
      default = [ ];
      description = ''
        Restic exclude patterns to append to the default backup's hardcoded cache-directory
        excludes. Other modules (for example thoughtfull.impermanence) contribute to this list.
      '';
      type = listOf str;
    };
    paths = mkOption {
      default = [ ];
      description = ''
        Paths for the default backup to back up. Other modules (for example
        thoughtfull.impermanence) contribute to this list.
      '';
      type = listOf str;
    };
    passwordFile = mkOption {
      default = ../nixosConfigurations/shared/secrets/restic-password.age;
      description = "Read the password shared by both repositories from an age-encrypted file.";
      type = nullOr path;
    };
    prune.enable = mkEnableOption ''
      the daily restic {command}`forget --prune` job for the R2 repository.
      Enable this on exactly one always-on host. The R2 backup runs hourly.
    '';
    r2.environmentFile = mkOption {
      default = if builtins.pathExists defaultR2EnvironmentFile then defaultR2EnvironmentFile else null;
      description = ''
        Age-encrypted EnvironmentFile for the R2 repository. Include
        `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_DEFAULT_REGION=auto`,
        and `RESTIC_REPOSITORY=s3:https://<account>.r2.cloudflarestorage.com/<bucket>`.
      '';
      type = nullOr path;
    };
    repositoryFile = mkOption {
      default = ../nixosConfigurations/shared/secrets/restic-repository.age;
      description = ''
        Path to the age-encrypted file containing the legacy S3 repository location.
      '';
      type = nullOr path;
    };
  };
}
