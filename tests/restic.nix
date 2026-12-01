{ nixpkgs, self, ... }:
let
  stubs = import ./stubs.nix;
  resticNode =
    extra:
    { config, pkgs, ... }:
    {
      imports = [
        ../nixosModules/restic.nix
        # Monitoring must be present so the restic module can register the prune
        # job in thoughtfull.monitoring.services; the overlay makes
        # pkgs.thoughtfull.writeFileScriptBin (used by monitoring) resolve.
        ../nixosModules/monitoring.nix
        stubs.ageSecrets
        { nixpkgs.overlays = [ self.overlays.thoughtfull ]; }
      ];
      services.restic.thoughtfull = {
        enable = true;
        environmentFile = pkgs.writeText "fake-restic-environment" "";
        r2.environmentFile = pkgs.writeText "fake-restic-r2-environment" ''
          RESTIC_REPOSITORY=/var/lib/restic-r2-test
          AWS_DEFAULT_REGION=auto
        '';
        # A path so the default job actually emits a backup command; real hosts
        # get their paths from other modules (for example thoughtfull.impermanence).
        paths = [ "/etc/restic-test-data" ];
        passwordFile = pkgs.writeText "fake-restic-password" "fake-password";
        repositoryFile = pkgs.writeText "fake-restic-repository" "/var/lib/restic-s3-test";
      }
      // extra;
      environment.systemPackages = [ pkgs.restic ];
      environment.etc = {
        "restic-test-data".text = "test backup contents";
        "restic-secrets/s3-environment".source = config.age.secrets.resticEnvironment.file;
        "restic-secrets/password".source = config.age.secrets.resticPassword.file;
        "restic-secrets/s3-repository".source = config.age.secrets.resticRepository.file;
        "restic-secrets/r2-environment".source = config.age.secrets.resticR2Environment.file;
      };
      # Use plaintext fixtures in place of agenix's decrypted files.
      age.secrets = {
        resticEnvironment.path = "/etc/restic-secrets/s3-environment";
        resticPassword.path = "/etc/restic-secrets/password";
        resticRepository.path = "/etc/restic-secrets/s3-repository";
        resticR2Environment.path = "/etc/restic-secrets/r2-environment";
      };
      # Enable monitoring so the onFailure wiring the restic module requests is
      # actually applied and observable at runtime.
      thoughtfull.monitoring = {
        enable = true;
        ntfyTopic = "test";
      };
    };
in
nixpkgs.testers.nixosTest {
  name = "restic";

  skipTypeCheck = true;
  skipLint = true;

  nodes = {
    # A plain host (for example a laptop): backs up hourly and never prunes.
    machine = resticNode { };
    # The designated always-on host also prunes the R2 repository daily.
    prunehost = resticNode { prune.enable = true; };
  };

  testScript = ''
    import json

    legacy = "restic -r /var/lib/restic-s3-test -p /etc/restic-secrets/password"

    start_all()
    machine.wait_for_unit("multi-user.target")
    prunehost.wait_for_unit("multi-user.target")

    with subtest("restic-stop-before-sleep is ordered before sleep.target"):
        before = machine.succeed(
            "systemctl show restic-stop-before-sleep.service --property=Before --value"
        )
        print(f"Before={before}")
        assert "sleep.target" in before, "expected Before= to include sleep.target"

    with subtest("restic-stop-before-sleep is wanted by sleep.target"):
        machine.succeed(
            "test -L /etc/systemd/system/sleep.target.wants/restic-stop-before-sleep.service"
        )

    with subtest("restic-stop-before-sleep stops the restic backup service"):
        exec_start = machine.succeed(
            "systemctl show restic-stop-before-sleep.service --property=ExecStart --value"
        )
        print(f"ExecStart={exec_start}")
        assert "restic-backups-default.service" in exec_start, (
            "expected ExecStart to stop restic-backups-default.service"
        )

    with subtest(
        "the hourly backup is backup-only: prune is decoupled so every host is not "
        "running the expensive repository-wide forget+prune 24x/day against the "
        "shared repo"
    ):
        unit = machine.succeed("systemctl cat restic-backups-default.service")
        print(f"unit:\n{unit}")
        assert "restic backup" in unit, "expected the default job to still run a backup"
        assert "forget" not in unit and "--prune" not in unit, (
            "expected the hourly default job to NOT forget/prune"
        )

    with subtest("R2 receives backups and existing S3 snapshots can be restored"):
        machine.succeed("systemctl stop restic-backups-default.timer")
        machine.succeed("restic-default init")
        machine.succeed(f"{legacy} init", f"{legacy} backup /etc/restic-test-data")
        s3 = json.loads(machine.succeed("restic-default --backend s3 --json snapshots"))
        assert len(s3) == 1
        machine.succeed("restic-default --backend=s3 restore latest --target /tmp/restored")
        machine.succeed("cmp /etc/restic-test-data /tmp/restored/etc/restic-test-data")
        machine.fail("restic-default --backend s3 backup /etc/restic-test-data")
        machine.fail("restic-default --backend typo snapshots")
        machine.succeed("systemctl start restic-backups-default.service")
        r2 = json.loads(machine.succeed("restic-default --json snapshots"))
        assert len(r2) == 1 and r2[0]["paths"] == ["/etc/restic-test-data"]
        assert json.loads(machine.succeed("restic-default --backend r2 --json snapshots")) == r2
        assert json.loads(machine.succeed("restic-default --backend s3 --json snapshots")) == s3

    with subtest("a host without prune.enable has no standalone prune job"):
        machine.fail("systemctl cat restic-backups-prune.service")
        machine.fail("systemctl cat restic-backups-prune-r2.service")

    with subtest("only R2 has a monitored, daily, prune-only job"):
        prunehost.fail(
            "systemctl cat restic-backups-prune.service",
            "systemctl cat restic-backups-prune.timer",
        )
        job = "restic-backups-prune-r2"
        service = f"{job}.service"
        unit = prunehost.succeed(f"systemctl cat {service}")
        assert "EnvironmentFile=/etc/restic-secrets/r2-environment" in unit
        assert "forget --prune" in unit and "restic backup" not in unit
        for option in ["--keep-hourly 24", "--keep-daily 7", "--keep-weekly 5",
                       "--keep-monthly 12", "--keep-yearly 75", "--max-unused 20%"]:
            assert option in unit, f"expected {job} to include {option}"
        assert f"alert-on-failure@{service}" in prunehost.succeed(
            f"systemctl show {service} --property=OnFailure --value"
        )
        timer = prunehost.succeed(f"systemctl cat {job}.timer")
        assert "OnCalendar=daily" in timer and "Persistent=true" in timer
        assert service in prunehost.succeed(
            "systemctl show restic-stop-before-sleep.service --property=ExecStart --value"
        )
        assert "130" in prunehost.succeed(
            f"systemctl show {service} --property=SuccessExitStatus --value"
        ).split()

    with subtest("manual S3 pruning works without the scheduled job"):
        machine.succeed(f"{legacy} backup --time '2020-01-01 00:00:00' /etc/restic-test-data")
        snapshots_command = "restic-default --backend=s3 --json snapshots"
        assert len(json.loads(machine.succeed(snapshots_command))) == 2
        machine.succeed("restic-default --backend=s3 forget --prune --keep-last 1")
        assert json.loads(machine.succeed(snapshots_command)) == s3

    with subtest(
        "restic-backups-default treats exit code 130 (restic's graceful response to being stopped) as success"
    ):
        success_exit_status = machine.succeed(
            "systemctl show restic-backups-default.service --property=SuccessExitStatus --value"
        )
        print(f"SuccessExitStatus={success_exit_status}")
        assert "130" in success_exit_status.split(), (
            "expected SuccessExitStatus to include 130 so restic-stop-before-sleep "
            "stopping the backup mid-run isn't reported as a failure"
        )
  '';
}
