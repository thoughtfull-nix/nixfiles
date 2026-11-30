{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.thoughtfull) binaryCache graphical;
  cfg = config.thoughtfull.systemPull;
  inherit (lib)
    mkDefault
    mkIf
    mkOption
    types
    ;
  hasCredentials =
    binaryCache.enable
    && (binaryCache.awsCredentialsFile != null || binaryCache.r2.credentialsFile != null);
  # Bake the host's cache location and credentials path into the script so it
  # runs with no arguments.
  system-pull = pkgs.thoughtfull.system-pull.override {
    inherit (binaryCache.store) bucket endpoint region;
    inherit (cfg) gcDeleteOlderThan gcKeepGenerations;
    credentialsFile = binaryCache.store.credentialsPath;
  };
in
{
  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = hasCredentials;
        message = ''
          thoughtfull.systemPull requires thoughtfull.binaryCache.enable to
          be true and thoughtfull.binaryCache.awsCredentialsFile or
          thoughtfull.binaryCache.r2.credentialsFile to be set: the pull
          script needs the binary cache substituter to realise the system
          closure and the same credentials to fetch the pointer file.
        '';
      }
    ];

    environment.systemPackages = [ system-pull ];

    systemd.services.system-pull = {
      description = mkDefault "Pull the latest system closure from the binary cache";
      # network-online.target is satisfied once at boot by
      # NetworkManager-wait-online.service (Type=oneshot, RemainAfterExit=yes)
      # and never re-checked afterwards. On a laptop that suspends, the target
      # stays "active" straight through sleep/resume, so this ordering is a
      # no-op after boot: if the daily timer's Persistent= catch-up run fires
      # right on wake (Wi-Fi not yet reassociated), nothing here blocks it.
      # Kept anyway because it is still correct at boot; the live check below
      # (ExecStartPre) is what actually guards against the stale-target case.
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      restartIfChanged = mkDefault false;
      # Keep the running instance alive if a pulled generation removes this
      # unit: otherwise activation would stop it (X-StopOnRemoval defaults to
      # true) and kill the switch it is running in-process.
      unitConfig.X-StopOnRemoval = mkDefault false;
      serviceConfig = {
        Type = mkDefault "oneshot";
        User = mkDefault "root";
        # Deliberately no EnvironmentFile: the AWS credentials are only needed
        # to fetch the pointer and realise the closure, so the script loads
        # them (via dotenvy) scoped to just those two commands. Putting them in
        # the unit environment would expose them to switch-to-configuration and
        # every activation script it runs in-process. The realise carries the
        # credentials itself because system-pull runs as root, whose `auto`
        # store realises in-process rather than through nix-daemon, so the
        # daemon's own EnvironmentFile (see binary-cache.nix) does not apply.
        #
        # Reference system-pull through /run/current-system so the ExecStart is
        # a stable path that does not change on every rebuild. This keeps the
        # unit byte-identical across generations, so switch-to-configuration
        # leaves it untouched during activation and does not kill the in-flight
        # switch the script runs in-process. The script takes no arguments; its
        # cache location and credentials path are baked in above.
        ExecStart = mkDefault "/run/current-system/sw/bin/system-pull";
        # Re-verify connectivity live on every start, since network-online.target
        # (see comment above) can be stale after resume. `nm-online` without -s
        # does a fresh check for an actual active connection (unlike -s, which
        # only checks the one-time boot startup milestone and would reproduce
        # the same staleness bug). Referenced through /run/current-system for
        # the same byte-identical-unit reason as ExecStart above.
        #
        # Only wired up when NetworkManager is actually enabled: nm-online is
        # only installed onto the system PATH by NixOS's networkmanager module
        # (environment.systemPackages), and hosts like the rpi4-based ones
        # force networkmanager.enable = false / useNetworkd = true (see
        # rpi4.nix). Referencing nm-online unconditionally would make
        # ExecStartPre fail on those hosts before ExecStart ever runs,
        # breaking every system-pull run rather than just the suspend/resume
        # race this is meant to fix.
        #
        # No -q: if this times out, we want nm-online's own diagnostic (which
        # connectivity state it was stuck in) in `journalctl -u system-pull`,
        # not just a bare "ExecStartPre failed with exit code 1" -- this whole
        # fix came out of having to dig through logs once already. A generous
        # 5-minute timeout (nm-online polls internally, so this doubles as the
        # retry) covers a slow Wi-Fi reassociation on wake; nothing else waits
        # on this oneshot (it's timer-triggered, not in the boot path), and
        # Type=oneshot disables TimeoutStartSec by default, so there's no
        # competing systemd start-timeout to race against. A wait genuinely
        # longer than that (captive portal, no network at all) needs a human
        # regardless, so failing and alerting rather than retrying further is
        # correct -- the daily timer catches the next scheduled run anyway.
        ExecStartPre = mkIf config.networking.networkmanager.enable (
          mkDefault "/run/current-system/sw/bin/nm-online -t 300"
        );
      };
    };

    systemd.timers.system-pull = {
      description = mkDefault "Daily pull of the latest system closure";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = mkDefault cfg.dates;
        Persistent = mkDefault true;
        RandomizedDelaySec = mkDefault "15min";
      };
    };
  };

  options.thoughtfull.systemPull = {
    dates = mkOption {
      default = if graphical.enable then "*-*-* 12:00:00" else "*-*-* 03:00:00";
      defaultText = ''"*-*-* 12:00:00" if graphical.enable else "*-*-* 03:00:00"'';
      description = ''
        `OnCalendar` expression for the daily pull timer. CI publishes
        new closures around 02:00 UTC, so the headless default of 03:00
        gives the slowest aarch64 build time to finish.
      '';
      type = types.str;
    };
    enable = mkOption {
      default = hasCredentials;
      defaultText = "thoughtfull.binaryCache.enable && (thoughtfull.binaryCache.awsCredentialsFile != null || thoughtfull.binaryCache.r2.credentialsFile != null)";
      description = ''
        Run `system-pull` daily to fetch the latest signed closure for
        this host from the binary cache and switch to it.

        Defaults to enabled whenever the binary cache is enabled and an
        `awsCredentialsFile` or `r2.credentialsFile` is configured — i.e. once the operator has
        committed the encrypted credentials file, every host turns this
        on automatically (opt-out per host).

        Installer/bootstrap images set this to `false` explicitly.
      '';
      type = types.bool;
    };
    gcDeleteOlderThan = mkOption {
      default = "14d";
      description = ''
        `nix-collect-garbage --delete-older-than` window, run after every
        successful switch when `gcKeepGenerations` is null. With the default
        daily pull this keeps roughly 14 generations available for rollback
        before reclaiming their space.

        GC runs synchronously at the end of the `system-pull` script itself
        rather than via `nix.gc.automatic`'s independent timer, so no GC run
        can ever land while a just-fetched closure is realised but not yet
        rooted, and old generations are only deleted once the new one has
        proven it activates.
      '';
      type = types.str;
    };
    gcKeepGenerations = mkOption {
      default = null;
      type = types.nullOr types.ints.positive;
      description = ''
        Number of system generations to keep after a successful switch,
        including the current generation. When set, this takes precedence over
        `gcDeleteOlderThan` and limits pruning to the system profile.
      '';
    };
  };
}
