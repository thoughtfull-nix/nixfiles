# Lightweight nix eval check (not a nixosTest/VM boot) for system-pull.nix:
# verifying the timer schedule, the unit's ExecStart/X-StopOnRemoval/
# EnvironmentFile wiring, the nix.conf substituter/trusted-key wiring, and the
# generated script's credential handling (dotenvy scoping, no sourcing, no
# systemd-run, bucket/region/creds-path baked in).
#
# A VM boot was considered and rejected: none of the above depends on
# system-pull actually running -- every assertion here reads either plain
# config (timer/unit options, nix.conf settings) or the generated script's own
# text. Reading that text does realize the (tiny, dependency-free) script
# derivation via builtins.readFile, but that's a sub-second build, not a VM
# boot, and it's the same generated file a VM's `cat` would have read anyway.
{ self, nixpkgs, ... }:
let
  inherit (nixpkgs) lib;
  inherit (self.inputs.nixpkgs.lib) nixosSystem;
  stubs = import ./stubs.nix;

  commonModules = [
    { nixpkgs.overlays = [ self.overlays.thoughtfull ]; }
    ../nixosModules/binary-cache.nix
    ../nixosModules/system-pull.nix
    stubs.ageSecrets
    stubs.graphicalEnable
  ];

  mkEval =
    extraModule:
    nixosSystem {
      system = nixpkgs.stdenv.hostPlatform.system;
      lib = self.lib;
      modules = commonModules ++ [ extraModule ];
    };

  # Credentials configured, default `enable` propagates to true.
  headless = mkEval (
    { pkgs, ... }:
    {
      thoughtfull.binaryCache.awsCredentialsFile = pkgs.writeText "fake-creds" "AWS_ACCESS_KEY_ID=x\nAWS_SECRET_ACCESS_KEY=y\n";
    }
  );
  graphical = mkEval (
    { pkgs, ... }:
    {
      thoughtfull.graphical.enable = true;
      thoughtfull.binaryCache.awsCredentialsFile = pkgs.writeText "fake-creds" "AWS_ACCESS_KEY_ID=x\nAWS_SECRET_ACCESS_KEY=y\n";
    }
  );
  # No credentials => systemPull default is false, no timer/service.
  noCredentials = mkEval { thoughtfull.binaryCache.awsCredentialsFile = null; };
  # NetworkManager explicitly enabled (e.g. hydor via graphical.nix): nm-online
  # is guaranteed to be installed, so the live connectivity check should apply.
  # `headless` deliberately leaves NetworkManager off (its default), standing
  # in for hosts like tislit -- rpi4.nix forces networkmanager.enable = false
  # and useNetworkd = true, so nm-online is never installed there and
  # referencing it unconditionally would make every system-pull run fail.
  networkManager = mkEval (
    { pkgs, ... }:
    {
      networking.networkmanager.enable = true;
      thoughtfull.binaryCache.awsCredentialsFile = pkgs.writeText "fake-creds" "AWS_ACCESS_KEY_ID=x\nAWS_SECRET_ACCESS_KEY=y\n";
    }
  );
  # Mid-migration host: R2 credentials committed alongside the old S3 ones.
  # R2 replaces S3 on this host rather than running beside it, because Nix's
  # AWS credential chain prefers environment variables over a named profile, so
  # the daemon can only hold one cache's keys at a time.
  r2Endpoint = "0123abcd.r2.cloudflarestorage.com";
  r2 = mkEval (
    { pkgs, ... }:
    {
      thoughtfull.binaryCache = {
        awsCredentialsFile = pkgs.writeText "fake-creds" "AWS_ACCESS_KEY_ID=x\nAWS_SECRET_ACCESS_KEY=y\n";
        r2 = {
          credentialsFile = pkgs.writeText "fake-r2-creds" "AWS_ACCESS_KEY_ID=x\nAWS_SECRET_ACCESS_KEY=y\n";
          endpoint = r2Endpoint;
        };
      };
    }
  );
  # Host with only R2 credentials (after the S3 ones are dropped).
  r2Only = mkEval (
    { pkgs, ... }:
    {
      thoughtfull.binaryCache.r2 = {
        credentialsFile = pkgs.writeText "fake-r2-creds" "AWS_ACCESS_KEY_ID=x\nAWS_SECRET_ACCESS_KEY=y\n";
        endpoint = r2Endpoint;
      };
    }
  );
  # Host overriding the default GC retention window.
  customRetention = mkEval (
    { pkgs, ... }:
    {
      thoughtfull.systemPull.gcDeleteOlderThan = "30d";
      thoughtfull.binaryCache.awsCredentialsFile = pkgs.writeText "fake-creds" "AWS_ACCESS_KEY_ID=x\nAWS_SECRET_ACCESS_KEY=y\n";
    }
  );
  countRetention = mkEval (
    { pkgs, ... }:
    {
      thoughtfull.systemPull.gcKeepGenerations = 2;
      thoughtfull.binaryCache.awsCredentialsFile = pkgs.writeText "fake-creds" "AWS_ACCESS_KEY_ID=x\nAWS_SECRET_ACCESS_KEY=y\n";
    }
  );

  headlessUnit = headless.config.systemd.services.system-pull;
  headlessTimer = headless.config.systemd.timers.system-pull.timerConfig;
  graphicalTimer = graphical.config.systemd.timers.system-pull.timerConfig;
  networkManagerUnit = networkManager.config.systemd.services.system-pull;

  systemPullPkg = lib.head (
    builtins.filter (p: (p.name or "") == "system-pull") headless.config.environment.systemPackages
  );
  script = builtins.readFile "${systemPullPkg}/bin/system-pull";
  customRetentionPkg = lib.head (
    builtins.filter (
      p: (p.name or "") == "system-pull"
    ) customRetention.config.environment.systemPackages
  );
  customRetentionScript = builtins.readFile "${customRetentionPkg}/bin/system-pull";
  countRetentionPkg = lib.head (
    builtins.filter (
      p: (p.name or "") == "system-pull"
    ) countRetention.config.environment.systemPackages
  );
  countRetentionScript = builtins.readFile "${countRetentionPkg}/bin/system-pull";
  r2Pkg = lib.head (
    builtins.filter (p: (p.name or "") == "system-pull") r2.config.environment.systemPackages
  );
  r2Script = builtins.readFile "${r2Pkg}/bin/system-pull";
  r2Substituter = "s3://thoughtfull-nix-cache-r2?endpoint=${r2Endpoint}&region=auto&priority=50";
  s3Substituters =
    cfg: lib.filter (lib.hasPrefix "s3://") (cfg.nix.settings.extra-substituters or [ ]);
  # Strip comment lines so checks aren't fooled by prose (mirrors the original
  # VM test, which stripped comments from the same generated script).
  code = lib.concatStringsSep "\n" (
    builtins.filter (line: builtins.match "[[:space:]]*#.*" line == null) (lib.splitString "\n" script)
  );
  codeLines = lib.splitString "\n" code;
  realiseLine = lib.findFirst (l: lib.hasInfix "--realise" l) "" codeLines;
  switchLine = lib.findFirst (l: lib.hasInfix "switch-to-configuration" l) "" codeLines;
  gcLine = lib.findFirst (l: lib.hasInfix "nix-collect-garbage" l) "" codeLines;
  switchIndex = lib.lists.findFirstIndex (l: lib.hasInfix "switch-to-configuration" l) null codeLines;
  gcIndex = lib.lists.findFirstIndex (l: lib.hasInfix "nix-collect-garbage" l) null codeLines;
  switchToConfigLines = lib.filter (l: lib.hasInfix "switch-to-configuration" l) codeLines;
  # The second switch-to-configuration invocation, after the first (the
  # actual switch) and GC: `boot`, to reinstall the boot loader and prune
  # entries for the generations GC just deleted.
  afterSwitchLines = lib.drop (switchIndex + 1) codeLines;
  bootLine = lib.findFirst (l: lib.hasInfix "switch-to-configuration" l) "" afterSwitchLines;
  bootIndexInAfter = lib.lists.findFirstIndex (
    l: lib.hasInfix "switch-to-configuration" l
  ) null afterSwitchLines;
  bootIndex = if bootIndexInAfter == null then null else switchIndex + 1 + bootIndexInAfter;

  checks = [
    {
      name = "headless default: timer fires at 3am";
      ok = headlessTimer.OnCalendar == "*-*-* 03:00:00";
    }
    {
      name = "headless default: 15min randomized delay, persistent";
      ok = headlessTimer.RandomizedDelaySec == "15min" && headlessTimer.Persistent;
    }
    {
      name = "graphical default: timer fires at noon";
      ok = graphicalTimer.OnCalendar == "*-*-* 12:00:00";
    }
    {
      name = "service invokes system-pull with no arguments, no store path baked in";
      ok = headlessUnit.serviceConfig.ExecStart == "/run/current-system/sw/bin/system-pull";
    }
    {
      # network-online.target is satisfied once at boot by
      # NetworkManager-wait-online.service (Type=oneshot, RemainAfterExit=yes)
      # and never re-checked. On a laptop that suspends, the target stays
      # "active" straight through sleep/resume, so After=/Wants= on it is a
      # no-op after boot: if the daily timer's Persistent= catch-up fires
      # right after wake (Wi-Fi not yet reassociated), nothing blocks it. A
      # live nm-online check (no -s, which only checks the boot-time startup
      # milestone) re-verifies connectivity on every start instead -- but only
      # where NetworkManager is actually enabled, so nm-online is guaranteed
      # to be installed.
      name = "NetworkManager enabled: waits for a live connectivity check before pulling, not just the stale network-online.target";
      ok = networkManagerUnit.serviceConfig.ExecStartPre == "/run/current-system/sw/bin/nm-online -t 300";
    }
    {
      name = "NetworkManager disabled (e.g. rpi4/networkd hosts): no ExecStartPre referencing nm-online, which wouldn't be installed";
      ok = !(headlessUnit.serviceConfig ? ExecStartPre);
    }
    {
      name = "AWS credentials must not be loaded into system-pull.service's environment";
      ok = !(headlessUnit.serviceConfig ? EnvironmentFile);
    }
    {
      name = "service opts out of stop-on-removal so an in-flight switch survives";
      ok = headlessUnit.unitConfig."X-StopOnRemoval" == false;
    }
    {
      name = "switch-to-configuration runs in-process, not via systemd-run";
      ok = lib.hasInfix "switch-to-configuration" code && !(lib.hasInfix "systemd-run" code);
    }
    {
      name = "credentials are loaded scoped via dotenvy, not sourced";
      ok = lib.hasInfix "dotenvy -f" code && !(lib.hasInfix "source " code);
    }
    {
      name = "the closure is realised with credentials scoped to that command";
      ok = lib.hasInfix "dotenvy -f" realiseLine;
    }
    {
      name = "switch-to-configuration does not receive the AWS credentials";
      ok = !(lib.hasInfix "dotenvy" switchLine);
    }
    {
      name = "bucket, region, and credentials path are baked into the script";
      ok =
        lib.hasInfix ''bucket="thoughtfull-nix-cache"'' script
        && lib.hasInfix ''region="us-east-1"'' script
        && lib.hasInfix ''creds_file="/run/agenix/nix-cache-credentials"'' script;
    }
    {
      name = "nix.conf gets s3:// substituter (ranked after cache.nixos.org) and trusted public key";
      ok =
        lib.elem "s3://thoughtfull-nix-cache?region=us-east-1&priority=50" headless.config.nix.settings.extra-substituters
        && lib.any (
          k: lib.hasPrefix "nix-cache.thoughtfull.systems-1:" k
        ) headless.config.nix.settings.extra-trusted-public-keys;
    }
    {
      name = "S3 host: pointer is fetched from AWS S3, not a custom endpoint";
      ok = !(lib.hasInfix "--endpoint-url" code);
    }
    {
      name = "S3 host: nix-daemon gets the S3 credentials";
      ok =
        headless.config.systemd.services.nix-daemon.serviceConfig.EnvironmentFile
        == "/run/agenix/nix-cache-credentials";
    }
    {
      name = "R2 host: R2 is the only s3:// substituter, ranked after cache.nixos.org";
      ok = s3Substituters r2.config == [ r2Substituter ];
    }
    {
      name = "R2 host: nix-daemon gets the R2 credentials, not the S3 ones";
      ok =
        r2.config.systemd.services.nix-daemon.serviceConfig.EnvironmentFile
        == "/run/agenix/nix-cache-r2-credentials";
    }
    {
      name = "R2 host: R2 credentials secret is declared";
      ok = r2.config.age.secrets ? nix-cache-r2-credentials;
    }
    {
      name = "R2 host: bucket, region, endpoint, and R2 credentials path are baked into the script";
      ok =
        lib.hasInfix ''bucket="thoughtfull-nix-cache-r2"'' r2Script
        && lib.hasInfix ''region="auto"'' r2Script
        && lib.hasInfix ''endpoint="${r2Endpoint}"'' r2Script
        && lib.hasInfix ''creds_file="/run/agenix/nix-cache-r2-credentials"'' r2Script;
    }
    {
      name = "R2 host: pointer is fetched from the R2 endpoint";
      ok = lib.hasInfix "--endpoint-url" r2Script;
    }
    {
      name = "R2-only host: system-pull is enabled and R2 is the substituter";
      ok =
        r2Only.config.systemd.timers ? system-pull && s3Substituters r2Only.config == [ r2Substituter ];
    }
    {
      name = "no credentials: no system-pull timer or service";
      ok =
        !(noCredentials.config.systemd.timers ? system-pull)
        && !(noCredentials.config.systemd.services ? system-pull);
    }
    {
      name = "no credentials: no s3 substituter";
      ok =
        !(lib.any (s: lib.hasInfix "s3://" s) (
          noCredentials.config.nix.settings.extra-substituters or [ ]
        ));
    }
    {
      name = "collects garbage after a switch, with the default 14-day retention window";
      ok =
        lib.hasInfix ''gc_keep_generations=""'' code
        && lib.hasInfix "nix-collect-garbage" gcLine
        && lib.hasInfix "--delete-older-than 14d" gcLine;
    }
    {
      # GC must run only after switch-to-configuration has succeeded: deleting
      # old generations before the new one has proven it activates would
      # remove the rollback safety net for nothing. Sequencing it inside this
      # oneshot script (rather than an independent nix.gc.automatic timer)
      # also means no other GC run can ever race the realise -> nix-env --set
      # window above, where the freshly fetched closure is briefly unrooted.
      name = "garbage collection runs after switch-to-configuration, not before";
      ok = switchIndex != null && gcIndex != null && gcIndex > switchIndex;
    }
    {
      name = "garbage collection does not receive the AWS credentials";
      ok = !(lib.hasInfix "dotenvy" gcLine);
    }
    {
      name = "gcDeleteOlderThan is overridable per host";
      ok = lib.hasInfix "--delete-older-than 30d" customRetentionScript;
    }
    {
      name = "gcKeepGenerations sets the system profile retention count";
      ok =
        lib.hasInfix ''gc_keep_generations="2"'' countRetentionScript
        && lib.hasInfix ''-p /nix/var/nix/profiles/system --delete-generations "+''${gc_keep_generations}"'' countRetentionScript;
    }
    {
      # nix-collect-garbage never touches boot loader entries, and a second
      # collect-garbage run would be a no-op (nothing left to delete) -- what
      # actually prunes the menu is re-running switch-to-configuration with
      # the `boot` action, which reinstalls the boot loader and then exits
      # immediately, without redoing activation or restarting anything.
      name = "reinstalls the boot loader after GC (switch-to-configuration boot), to prune entries for now-deleted generations";
      ok = lib.hasInfix ''switch-to-configuration" boot'' bootLine;
    }
    {
      name = "boot loader reinstall runs after garbage collection, not before";
      ok = bootIndex != null && gcIndex != null && bootIndex > gcIndex;
    }
    {
      name = "switch-to-configuration is invoked exactly twice: switch, then boot";
      ok = lib.length switchToConfigLines == 2;
    }
    {
      name = "the boot loader reinstall does not receive the AWS credentials";
      ok = !(lib.hasInfix "dotenvy" bootLine);
    }
  ];

  failed = builtins.filter (c: !c.ok) checks;
in
if failed != [ ] then
  throw ''
    system-pull test failed:
    ${builtins.concatStringsSep "\n" (map (c: "  - ${c.name}") failed)}

    generated script:
    ${script}
  ''
else
  nixpkgs.runCommand "system-pull-test" { } "touch $out"
