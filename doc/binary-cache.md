# Binary cache: architecture

This document describes how the `thoughtfull-nix` fleet upgrades itself. For
operational procedures (provisioning, rotations, debugging), see
[`binary-cache-runbook.md`](./binary-cache-runbook.md).

## Cloudflare R2

CI publishes system closures, host pointers, and flake check outputs to
`thoughtfull-nix-cache-r2`. Cloudflare R2 speaks the S3 API, so Nix uses an
`s3://` store URI with the Cloudflare endpoint and the `auto` region.

## Goals

Hosts in the fleet are upgraded daily without:

- Each host fetching the flake source from GitHub (no per-host PAT needed).
- Each host re-evaluating and compiling NixOS (a Raspberry Pi 4 building
  `tislit` is unhappy).
- Operating a separate build server (no EC2 instance to keep alive).

GitHub Actions is the trusted builder. Every host pulls a pre-built, signed
system closure directly from Cloudflare R2 once a day.

## Topology

```
┌───────────────────────────────────────────────────────────────────┐
│ GitHub Actions  (.github/workflows/build-and-push.yml)            │
│   daily cron, push-to-main, workflow_dispatch                     │
│   matrix: aegle + hydor (x86_64), buna + tislit (aarch64)         │
│                                                                   │
│   1. nix-installer-action with KRYPTONIX_ACCESS_TOKEN             │
│      + extra-substituters s3://… (incremental builds)             │
│   2. Configure the R2 profile for the runner and nix-daemon       │
│   3. nix build using the pinned nixpkgs revision                  │
│        .#nixosConfigurations.${host}.config.system.build.toplevel │
│   4. push-to-cache.bash uploads signed paths to R2                │
│   5. write latest.json + aws s3 cp to hosts/${host}/latest.json   │
└───────────────────────────────────────────────────────────────────┘
                              │ HTTPS (CI R2 writer token)
                              ▼
                  ┌─────────────────────────┐
                  │ Cloudflare R2           │
                  │ thoughtfull-nix-cache-r2│
                  │   /<hash>.narinfo       │
                  │   /nar/...              │
                  │   /nix-cache-info       │
                  │   /hosts/${host}/       │
                  │       latest.json       │
                  └─────────────────────────┘
                              │ HTTPS (per-host R2 read token)
                              ▼
                  ┌─────────────────────────┐
                  │ NixOS hosts             │  daily systemd timer
                  │  - aws s3 cp latest.json│
                  │  - nix-store --realise  │   (s3:// substituter)
                  │  - nix-env --set        │
                  │  - switch-to-config…    │
                  └─────────────────────────┘
```

## Trust model

The signing key is the trust root. Any store path signed with it is trusted
by every host. The bucket being private is only a *confidentiality* control
(prevents store-path enumeration by outsiders); a public bucket would be
safe to *trust* but would leak hostnames, software versions, and config
shape.

The R2 tokens are scoped to the cache bucket:

- Main-branch publishing jobs receive an Object Read & Write token from the
  `nix-cache-writer` GitHub environment. Flake Check pull requests and Pages
  use an Object Read only token. Pull requests without secrets use public
  substituters.
- Each host has an Object Read only token in its own
  `nixosConfigurations/<host>/secrets/nix-cache-r2-credentials.age`,
  encrypted to that host and the master keys. The Nix daemon loads the
  decrypted file, and `system-pull` loads it for the fetch and realise commands.

CI installs the token in the runner's `r2` profile and passes a root-only copy
of the credentials file to `nix-daemon` via `AWS_SHARED_CREDENTIALS_FILE`.
A cleanup step removes both copies when the job finishes.

The signing key lives in two places:

- GitHub Actions secret `CACHE_SIGNING_KEY` (the private half, used at
  build time).
- `nixosConfigurations/shared/secrets/cache-signing-key.age`:
  disaster-recovery backup. No host needs the private key at runtime.

The public half is committed in cleartext as the default value of the
`publicKey` option in `nixosModules/binary-cache.nix`. Its key name is
`nix-cache.thoughtfull.systems-1`; every `trusted-public-keys` entry must use
that exact name because Nix matches signatures by name as well as key
material.

## Data flow per daily run

1. GitHub Actions matrix triggers at 02:00 UTC (and on every push to `main`).
2. Each matrix job configures the `r2` writer profile for the runner and
   the Nix daemon.
3. Each matrix job builds
   `.#nixosConfigurations.<host>.config.system.build.toplevel` against
   whatever `nixpkgs` revision `flake.lock` currently pins (see
   `update-flakes.yml` below for how that revision advances).
4. The build step downloads existing paths from the configured substituters.
   Nix tries `cache.nixos.org` (priority 40) before R2 (priority 50).
5. `push-to-cache.bash` stages signed NARs and narinfos for paths missing
   from both R2 and `cache.nixos.org`, then uploads them to R2.
6. `aws s3 cp` writes `hosts/<host>/latest.json` to R2 with `storePath`,
   `gitRev`, and `builtAt`, and sets `Cache-Control: no-cache`.
7. At 03:00 UTC (headless) / 12:00 local (graphical), the `system-pull.timer`
   on each host fires. The script `pkgs.thoughtfull.system-pull`:
   - Fetches `hosts/<hostname>/latest.json` with `aws s3 cp`.
   - Compares the target `storePath` with `readlink /run/current-system`;
     exits early if equal.
   - `nix-store --realise <storePath>` (substituter fetches signed NAR from
     R2, signature verified against the trusted public key).
   - `nix-env -p /nix/var/nix/profiles/system --set <storePath>` registers
     the generation so `nixos-rebuild list-generations` and rollback work.
   - `<storePath>/bin/switch-to-configuration switch` activates it.

## What updates daily vs only on commit

| Input | Source of fresh-ness |
|---|---|
| `nixpkgs`, `commonplace`, `claude-desktop`, `codex-desktop` | `update-flakes.yml` runs `nix flake update` on these inputs daily at 10:00 UTC and pushes the bumped `flake.lock` directly to `main` if it changed. |
| `nixfiles` (this repo) | `actions/checkout@v4` always reads the current tip of `main`. |
| `kryptonix`, `agenix`, `disko`, `impermanence`, `nixos-hardware`, `flake-utils`, `systems`, `devenv`, `unstable` | Pinned by `flake.lock`. Only update via a PR that runs `nix flake update <input>`. |

**Why the S3 substituter needs an explicit `priority`:** the priority of a
Nix substituter normally comes from the `Priority:` line in its own
`nix-cache-info` (`cache.nixos.org` advertises 40). But for the S3 store
type specifically, if the substituter URL doesn't set `?priority=`
explicitly, Nix's S3 store defaults that store's priority to **0** (the
highest possible priority, not a neutral middle value), regardless of
what any other cache advertises (`nix help-stores`, S3 Binary Cache Store
settings). Left unset, this bucket unconditionally outranked
`cache.nixos.org` for every path it had ever cached, including ordinary
nixpkgs packages `cache.nixos.org` already carries for free. That's the
actual root cause of the August 2026 egress spike, not a stale pin or a
too-fresh one. Setting `priority=50` on the S3 URL (any value above 40)
fixes it directly: `cache.nixos.org` wins whenever both have a path, and
R2 remains the fallback for derivations unique to this flake (custom
packages, host-specific units) that no public cache ever sees.

`build-and-push.yml` and `flake-check.yml` also no longer
`--override-input` nixpkgs to the live branch tip on every run. That
wasn't the source of the cost, but re-resolving to a fresh revision on
every push/PR/`cron` run is still unnecessary churn once the priority fix
above is in place: pinning via `flake.lock`, bumped once a day, means
ordinary pushes throughout the day reuse the same already-resolved
revision instead of re-resolving on every run.

`update-flakes.yml` pushes using the default `GITHUB_TOKEN`, whose
commits don't trigger other workflows' `push` triggers (a GitHub Actions
anti-recursion rule), so the bump itself doesn't kick off an immediate
`build-and-push.yml`/`flake-check.yml` run. That's fine: `build-and-push.yml`'s
own 02:00 UTC `cron` picks up the new pin on its next run, and a broken
revision would show up as that job failing.

## File-system layout per host

- `/etc/ssh/ssh_host_ed25519_key` (or `/persistent/etc/ssh/ssh_host_ed25519_key`
  on impermanence-enabled hosts)—agenix identity for decrypting `.age`
  files at activation.
- `/run/agenix/nix-cache-r2-credentials`—decrypted R2 credentials,
  referenced as `EnvironmentFile` by `nix-daemon` and `system-pull`.
- `/nix/var/nix/profiles/system`—generation pointer updated by `system-pull`.
- `/run/current-system`—symlink to the active generation.

## R2 bucket layout

```
s3://thoughtfull-nix-cache-r2/
├── nix-cache-info               # written by `nix copy --to s3://…`
├── <hash>.narinfo               # one per store path
├── nar/<hash>.nar.xz            # NAR blobs
└── hosts/
    └── <host>/latest.json        # { storePath, gitRev, builtAt }
```

No age-based lifecycle expiration: do **not** expire objects under `nar/` by
age. A NAR and its narinfo live at different prefixes (`nar/<hash>.nar.*` vs
`<hash>.narinfo`), so an age rule on `nar/` deletes the NAR while the narinfo
survives. That does **not** degrade to a harmless cache-miss: the narinfo still
advertises the NAR, so `nix-store --realise` fails outright (`some references …
could not be realised`), and `nix copy` never re-uploads the NAR because it
treats a present narinfo as proof the path is cached. Age is also the wrong
signal for a content-addressed store: a stable dependency stays referenced
indefinitely yet is never rebuilt, so it is the first to expire. Old builds are
simply retained; if the bucket ever needs trimming, keep whatever the current
`hosts/*/latest.json` closures reference and delete the rest, never by age.

## Why no EC2 server

GitHub Actions builds the closures and R2 serves them directly. The pipeline
needs no cache server, DNS record, TLS certificate, or server-side Nix store
maintenance. Each host authenticates with its own read-only token.
