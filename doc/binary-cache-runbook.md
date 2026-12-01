# Binary cache: runbook

Operational procedures for the daily build-and-pull pipeline. See
[`binary-cache.md`](./binary-cache.md) for the architecture this acts on.

Each section is self-contained. Prerequisites and exact commands first, then
verification.

---

## 1. Initial provisioning

One-time setup, performed by an operator with AWS console access and the
master agenix identity.

**Prerequisites:** AWS account, repo checked out, `direnv allow` to enter
the dev shell.

1. **Generate the cache signing key locally.** Never rotate this casually
   (see section 11).
   ```bash
   nix key generate-secret --key-name nix-cache.thoughtfull.systems-1 \
     > /tmp/cache-priv
   nix key convert-secret-to-public < /tmp/cache-priv > /tmp/cache-pub
   ```

2. **Commit the public half** as the default value of `publicKey` in
   `nixosModules/binary-cache.nix` and in the
   `extra-trusted-public-keys` values in `.github/workflows/`. Replace
   `REPLACE_WITH_BASE64_PUBLIC_KEY` in each place. Keep the exact
   `nix-cache.thoughtfull.systems-1` name in every location; Nix rejects a
   signature when the trusted key has a different name, even if its base64 key
   material matches.

3. **Encrypt and commit the signing-key backup.** No host needs it at
   runtime, but this is the disaster-recovery copy.
   ```bash
   nixfiles secret encrypt shared cache-signing-key < /tmp/cache-priv
   shred -u /tmp/cache-priv
   ```

4. **Paste the signing key into GitHub Actions.** Decrypt the just-encrypted
   backup and paste the multiline value:
   ```bash
   age -d -i master-identities.txt \
       nixosConfigurations/shared/secrets/cache-signing-key.age
   ```
   In the repo settings → Secrets and variables → Actions → New repository
   secret: `CACHE_SIGNING_KEY` ← paste the value.

5. **Create the S3 bucket.** AWS console or CLI:
   ```bash
   aws s3api create-bucket --bucket thoughtfull-nix-cache --region us-east-1
   aws s3api put-public-access-block --bucket thoughtfull-nix-cache \
     --public-access-block-configuration \
     "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"
   ```
   Do **not** add an age-based lifecycle rule on `nar/`: it deletes NAR blobs
   while their narinfos (a different prefix) survive, which silently breaks
   every closure that still needs them (see section 12). Leave the bucket
   without expiration; trim by what the current host pointers still reference
   if it ever grows too large.

6. **Create the CI AWS identities.** CI uses short-lived GitHub OIDC roles;
   hosts each use their own long-lived read-only IAM user, created
   individually per host in section 2.

   The reader and writer roles below share this read-only policy:
   ```json
   {
     "Version": "2012-10-17",
     "Statement": [
       {
         "Effect": "Allow",
         "Action": "s3:ListBucket",
         "Resource": "arn:aws:s3:::thoughtfull-nix-cache"
       },
       {
         "Effect": "Allow",
         "Action": "s3:GetObject",
         "Resource": "arn:aws:s3:::thoughtfull-nix-cache/*"
       }
     ]
   }
   ```

   Add `https://token.actions.githubusercontent.com` as an IAM OIDC
   provider with audience `sts.amazonaws.com`. Then create these roles:

   - `NixCacheReader`: the policy above; used by Flake Check and
     Pages.
   - `NixCacheWriter`: the policy above plus `s3:PutObject` on
     `arn:aws:s3:::thoughtfull-nix-cache/*`; used by Build and Push.

   Use this trust-policy condition for `NixCacheReader`:
   ```json
   "Condition": {
     "StringEquals": {
       "token.actions.githubusercontent.com:aud": "sts.amazonaws.com",
       "token.actions.githubusercontent.com:sub": [
         "repo:thoughtfull-nix/nixfiles:ref:refs/heads/main",
         "repo:thoughtfull-nix/nixfiles:pull_request"
       ]
     }
   }
   ```

   Restrict `NixCacheWriter` to `main`. Jobs that use the
   `nix-cache-writer` environment (section 15) present the environment
   subject instead of the branch; that environment only deploys from `main`:
   ```json
   "Condition": {
     "StringEquals": {
       "token.actions.githubusercontent.com:aud": "sts.amazonaws.com",
       "token.actions.githubusercontent.com:sub": [
         "repo:thoughtfull-nix/nixfiles:ref:refs/heads/main",
         "repo:thoughtfull-nix/nixfiles:environment:nix-cache-writer"
       ]
     }
   }
   ```

   Both trust policies use the federated principal:
   `arn:aws:iam::481411455398:oidc-provider/token.actions.githubusercontent.com`
   and action `sts:AssumeRoleWithWebIdentity`.

7. **Verify the workflow role identifiers.** They're non-secret configuration
   committed in `.github/workflows/`:
   ```text
   arn:aws:iam::481411455398:role/NixCacheReader
   arn:aws:iam::481411455398:role/NixCacheWriter
   ```
   Do not create `AWS_ACCESS_KEY_ID` or `AWS_SECRET_ACCESS_KEY` GitHub
   Actions secrets. The workflows use `id-token: write` and
   `aws-actions/configure-aws-credentials` to obtain temporary credentials.
   The action writes a mode-`0600` default profile instead of exporting
   credential environment variables. Because `nix-daemon` runs under
   systemd, the workflows copy that profile to the root-only
   `/run/nix-daemon-aws-credentials`, set `AWS_SHARED_CREDENTIALS_FILE` in a
   service drop-in, and restart the daemon. Build and Push refreshes both
   profile copies after the build so long ARM builds don't upload with
   expired credentials. An `always()` step removes both files after use.
   When migrating an existing repository, delete those legacy secrets after
   a successful OIDC-authenticated run.

8. **Create and wire each host's own IAM user and
   credentials**—see section 2, steps 3-4. Do this once per host in the
   initial fleet.

9. **Smoke-test the workflow.**
    ```bash
    gh workflow run build-and-push.yml
    gh run watch
    ```
    All matrix jobs should land. Then:
    ```bash
    AWS_PROFILE=<host-profile> aws s3 cp \
      's3://thoughtfull-nix-cache/hosts/<host>/latest.json' -
    ```
    Returns a `{storePath, gitRev, builtAt}` JSON object.

10. **Roll out the credentials option to hosts** by `nixos-rebuild
    --target-host` from a workstation (operator still has the GitHub PAT
    in their env). After the first switch, the host's `system-pull.timer`
    is wired up and takes over.

---

## 2. Onboarding a new host

**Prerequisites:** host's `nixosConfigurations/<host>.nix` and any host-
specific secrets are committed.

1. Add `<host>` to the matrix in `.github/workflows/build-and-push.yml`,
   matching the runner type to the system arch
   (`ubuntu-24.04` for x86_64, `ubuntu-24.04-arm` for aarch64).
2. Trigger the workflow: `gh workflow run build-and-push.yml`. Wait for
   the host's build to push its closure and write
   `hosts/<host>/latest.json`.
3. **Create this host's own IAM user.** In AWS IAM, create
   a user named `<host>` with the read-only policy from
   section 1 step 6, and generate an access key for it. Each host gets its
   own IAM user and key so that revoking or rotating one host's access
   never affects another host.
4. **Encrypt and wire this host's credentials.** Write the file in
   `EnvironmentFile` format and encrypt it to this host alone:
   ```bash
   cat > /tmp/creds <<EOF
   AWS_ACCESS_KEY_ID=AKIA...
   AWS_SECRET_ACCESS_KEY=...
   AWS_DEFAULT_REGION=us-east-1
   EOF
   nixfiles secret encrypt <host> nix-cache-credentials < /tmp/creds
   shred -u /tmp/creds
   ```
   Then point that host's config at its own encrypted file:
   ```nix
   thoughtfull.binaryCache.awsCredentialsFile =
     ./<host>/secrets/nix-cache-credentials.age;
   ```
5. Bootstrap the host with `nixos-anywhere` or the installer image. During
   the first deploy, the operator's environment must have the GitHub PAT
   so the flake fetches private inputs.
6. After first boot, the host's daily `system-pull.timer` is the
   self-updating mechanism. Confirm:
   ```bash
   systemctl start system-pull.service
   journalctl -u system-pull
   ```

---

## 3. Removing a host

1. Remove the host from the matrix in
   `.github/workflows/build-and-push.yml`.
2. Delete its pointer file (otherwise `system-pull` on a re-imaged host
   with the same name might pick up a stale closure):
   ```bash
   aws s3 rm s3://thoughtfull-nix-cache/hosts/<host>/latest.json
   ```
3. Archive the `nixosConfigurations/<host>.nix` and `<host>/` directory
   (delete or move).
4. Delete the host's `<host>` IAM user and access key in
   AWS IAM—it's no longer referenced by any other host's config.
5. After removing the host's SSH public key from the repository, run
   `nixfiles rekey shared` if that key was a recipient of shared secrets.

---

## 4. Failed `system-pull` on a client

```bash
journalctl -u system-pull -n 100
# Manual rerun:
systemctl start system-pull.service
```

Common causes:

| Symptom | Likely cause | Fix |
|---|---|---|
| `AccessDenied` on `aws s3 cp` | Host IAM key revoked / rotated. | Run rotation procedure (section 8). |
| `pointer file did not contain a storePath` | CI job failed and never wrote `latest.json`, or write was partial. | Check workflow status (section 5); manually re-trigger. |
| `path … is required, but no substituter has it` | Closure was pushed but signature is wrong. | Check `nix-store --query --requisites $target` against the bucket; manually re-run the build (section 6). |
| `some references of path … could not be realised` / `nar/… does not exist in binary cache` | Orphaned narinfo: the NAR is gone but its narinfo remains, so `nix copy` keeps skipping the re-upload. Historically caused by an age-based `nar/` lifecycle rule (now removed). | Re-run the build (section 6) after a `nixpkgs` bump usually re-uploads fresh paths; otherwise delete the stale narinfo so the next build re-pushes its NAR. |
| Network-unreachable | Host offline / S3 endpoint blocked. | Verify connectivity; the timer's `Persistent=true` will retry on next boot/connectivity. |

Rollback if `switch-to-configuration` left the system in a bad state:
```bash
nixos-rebuild --rollback switch
```

---

## 5. Failed GitHub Actions build

Open the run on the GitHub Actions UI. Common causes:

- **`KRYPTONIX_ACCESS_TOKEN` expired.** Rotate per section 9.
- **OIDC role assumption failed.** Verify the provider, trust policy, and
  workflow subject per section 7.
- **S3 returned `AccessDenied` after role assumption.** Verify the assumed
  role's S3 policy and bucket ARN.
- **Transient nixpkgs eval failure**—re-run the job: `gh run rerun <id>`.
- **An aarch64 build genuinely too slow for the 6-hour limit.** Re-trigger
  off-hours after the cache has warmed up from related builds; the second
  attempt usually completes via S3 substituter hits.

To manually re-trigger: `gh workflow run build-and-push.yml`.

---

## 6. Manual unscheduled rebuild + pull

When you need a host to pick up a fresh commit immediately:

```bash
# 1. push the commit
git push origin main

# 2. wait for / trigger the build
gh workflow run build-and-push.yml
gh run watch

# 3. on the target host, force the pull now
systemctl start system-pull.service
```

---

## 7. Maintaining CI OIDC access

There are no long-lived CI AWS credentials to rotate. AWS STS issues a new
short-lived session for each job.

For `Not authorized to perform sts:AssumeRoleWithWebIdentity`:

1. Confirm the AWS account has the GitHub provider
   `https://token.actions.githubusercontent.com` with audience
   `sts.amazonaws.com`.
2. Confirm the role trust policy's `sub` matches the workflow context:
   `repo:thoughtfull-nix/nixfiles:ref:refs/heads/main` for main,
   `repo:thoughtfull-nix/nixfiles:environment:nix-cache-writer` for a job
   using that environment, or `repo:thoughtfull-nix/nixfiles:pull_request`
   for a PR.
3. Confirm the job grants `id-token: write` and `contents: read`.
4. Confirm `role-to-assume` names the correct reader or writer role.
5. Confirm `$HOME/.aws/credentials` and
   `/run/nix-daemon-aws-credentials` exist with mode `0600`, the
   `nix-daemon.service` drop-in sets `AWS_SHARED_CREDENTIALS_FILE` to the
   latter, and the daemon restarted after role assumption.

For an unexpected `AccessDenied` from S3 after assumption succeeds, inspect
the role's S3 permissions rather than its trust policy. Reader jobs need
`s3:GetObject` and `s3:ListBucket`; Build and Push additionally needs
`s3:PutObject`.

If the AWS CLI succeeds but Nix reports `Path is invalid` followed by an S3
403, the runner has credentials but `nix-daemon` does not. Check the root-only
profile copy, `AWS_SHARED_CREDENTIALS_FILE`, and daemon restart. If upload
fails only after a long build, check that the workflow refreshed both profile
copies immediately before `nix copy`.

After changing a trust or permissions policy, trigger
`gh workflow run build-and-push.yml` and verify the role session in the job
log. To revoke CI access immediately, remove the matching GitHub subject from
the role trust policy; there are no access keys to delete.

If the repository still has legacy `AWS_ACCESS_KEY_ID` or
`AWS_SECRET_ACCESS_KEY` Actions secrets from the pre-OIDC setup, delete them
after confirming all workflows use role assumption.

---

## 8. Rotating host AWS credentials

Each host has its own IAM user and key (section 2, step 3), so rotation is
per host and never touches other hosts' credentials.

1. In AWS IAM, generate a new access key for `<host>`.
2. Write the new credentials as `EnvironmentFile` format and re-encrypt to
   that host alone:
   ```bash
   cat > /tmp/creds <<EOF
   AWS_ACCESS_KEY_ID=AKIA...
   AWS_SECRET_ACCESS_KEY=...
   AWS_DEFAULT_REGION=us-east-1
   EOF
   nixfiles secret encrypt <host> nix-cache-credentials < /tmp/creds
   shred -u /tmp/creds
   git commit -am "Rotate <host> cache host AWS credentials"
   git push
   ```
3. Trigger the workflow so the next pull-from-S3 source is the just-committed
   `main`.
4. On `<host>`, run `systemctl start system-pull.service`. (Or wait one day
   for the timer.)
5. Once that host has switched generations, delete its old access key in
   IAM.

If the host can't pull (e.g., it was offline during rotation), keep the old
key alive temporarily and rotate it out-of-band with
`nixos-rebuild --target-host`.

---

## 9. Rotating the `KRYPTONIX_ACCESS_TOKEN`

1. Generate a new PAT on GitHub with `repo` scope.
2. Update the `KRYPTONIX_ACCESS_TOKEN` GitHub Actions secret.
3. Delete the old PAT.

Workstations no longer use this token (they pull closures, not source), so
no per-host action is needed.

---

## 10. Pinning the fleet to a known-good generation

When something broke and you want every host on yesterday's build until you
ship a fix:

```bash
host='<host>'
# find yesterday's storePath from the CI run log or from S3:
aws s3 cp "s3://thoughtfull-nix-cache/hosts/${host}/latest.json" - | jq .

# manually write a pinned pointer for each host:
jq -n --arg p "/nix/store/<yesterday-hash>-nixos-system-${host}-…" \
      --arg r "<commit-sha>" \
      --arg t "$(date -u +%FT%TZ)" \
      '{storePath:$p, gitRev:$r, builtAt:$t}' \
  > /tmp/pinned.json
aws s3 cp /tmp/pinned.json \
  "s3://thoughtfull-nix-cache/hosts/${host}/latest.json" \
  --cache-control no-cache

# Repeat for each remaining host.
```

Disable the GitHub Actions workflow until you have a fix:
```bash
gh workflow disable build-and-push.yml
```

Don't forget to re-enable it after.

---

## 11. **DO NOT** rotate the signing key casually

The signing key is the trust root. Rotating it makes every previously pushed
closure untrusted by every host. If you must (suspected compromise):

1. Generate a new keypair (section 1.1).
2. Update `nixosModules/binary-cache.nix` (`publicKey` default) and
   `.github/workflows/build-and-push.yml`
   (`extra-trusted-public-keys`).
3. Re-encrypt `cache-signing-key.age` with the new private half. Update
   the `CACHE_SIGNING_KEY` GitHub Actions secret.
4. Empty the bucket (or leave it; old narinfos become unverifiable noise):
   ```bash
   aws s3 rm --recursive s3://thoughtfull-nix-cache/
   ```
5. **Clients cannot self-pull across this rotation**—they won't trust
   the new signature until they activate a generation with the updated
   `binary-cache.nix` (which trusts the new key). For each host, deploy
   from a workstation:
   ```bash
   nixos-rebuild --target-host '<host>' --use-remote-sudo switch \
     --flake '.#<host>'
   ```
6. Trigger the workflow to repopulate the bucket:
   `gh workflow run build-and-push.yml`.

---

## 12. Garbage-collecting the S3 cache

There is deliberately **no automatic GC**. Old builds accumulate in the bucket;
S3 storage is cheap and unbounded growth is preferred over a standing process
that can silently corrupt the cache. The bucket has **no lifecycle expiration**
— an earlier 60-day `nar/*` rule was removed after it deleted NAR blobs while
their narinfos survived, stranding closures that still referenced them (the
`could not be realised` failure in section 4).

If the bucket ever genuinely needs trimming, GC by **what the current pointers
still reference, never by age**: a store path's age says nothing about whether a
current closure still needs it, and deleting a NAR without its narinfo breaks
realisation. The safe procedure is:

1. Read every `hosts/*/latest.json` `storePath`.
2. Compute the union of their closures (follow the `References` in each
   narinfo).
3. Delete every `nar/*` and `*.narinfo` **not** in that reachable set, keeping
   anything newer than a grace window so an in-flight build is never reaped.

Run it as a one-off with delete-capable credentials and review the candidate
list before deleting; do not wire it up as a recurring job.

---

## 13. Updating other flake inputs

Inputs other than `nixpkgs` are pinned in `flake.lock` and only update via
explicit PRs.

```bash
nix flake update kryptonix  # or agenix, disko, impermanence, …
git checkout -b update-<input>
git commit -am "Update <input>"
gh pr create
# After merge: the next daily build picks up the new pin from main.
```

---

## 14. Disabling the cache temporarily

If the cache is broken and you want a host to continue receiving updates
via the legacy local-evaluation path:

```nix
# In nixosConfigurations/<host>.nix
thoughtfull = {
  systemPull.enable = false;
  binaryCache.enable = false;
  githubToken.tokenFile = ../nixosConfigurations/<host>/secrets/github-access-token.age;
};
system.autoUpgrade.enable = true;
```

`nixos-rebuild --target-host` to apply. Revert when the cache is healthy
again.

---

## 15. Moving to the R2 cache

One-time setup, in the Cloudflare dashboard:

1. Create an R2 bucket named `thoughtfull-nix-cache-r2`. It must not share the
   S3 bucket's name: Nix's local narinfo cache identifies a cache by `s3://`
   plus the bucket name, ignoring `endpoint`, so same-named caches would answer
   for each other.
2. Create R2 API tokens scoped to that bucket alone:
   - `nix-cache-writer`: Object Read & Write, for CI pushes from `main`.
   - `nix-cache-reader`: Object Read only, for pull request and Pages builds.
   - `<host>`: Object Read only, one per host, so revoking one host's token
     doesn't affect the others.
3. In GitHub, create an environment `nix-cache-writer` whose deployment
   branch policy allows only `main`, and give it the writer token's
   `R2_CACHE_WRITER_ACCESS_KEY_ID` and `R2_CACHE_WRITER_SECRET_ACCESS_KEY`
   secrets. Add the reader token as repository secrets
   `R2_CACHE_READER_ACCESS_KEY_ID` and `R2_CACHE_READER_SECRET_ACCESS_KEY`.
4. A job that uses an environment presents a different OIDC subject, so add
   `repo:thoughtfull-nix/nixfiles:environment:nix-cache-writer` to the
   `NixCacheWriter` trust policy (section 1, step 6) before merging.
5. Run `build-and-push.yml` once and confirm it uploaded to R2.

Then, per host:

1. Encrypt the host's read-only token to that host alone:
   ```bash
   cat > /tmp/creds <<EOF
   AWS_ACCESS_KEY_ID=...
   AWS_SECRET_ACCESS_KEY=...
   EOF
   nixfiles secret encrypt <host> nix-cache-r2-credentials < /tmp/creds
   shred -u /tmp/creds
   ```
2. Set `thoughtfull.binaryCache.r2.credentialsFile =
   ./<host>/secrets/nix-cache-r2-credentials.age;` in
   `nixosConfigurations/<host>.nix`, commit, and push.
3. After the next pull (or `systemctl start system-pull.service`), confirm
   `nix config show substituters` lists the R2 endpoint and the next
   pull succeeds.

When every host is on R2, remove the S3 cache: the `awsCredentialsFile`,
`bucket`, and `region` options, each host's `nix-cache-credentials.age`, the
S3 lines in the workflows, the `NixCacheWriter` and `NixCacheReader` roles,
the per-host IAM users, and the bucket itself.
