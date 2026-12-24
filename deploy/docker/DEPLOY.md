# CodeGraph Hub deployment

The CodeGraph Hub on `192.168.0.56` is a **hand-run Docker Compose stack** under
`/opt/codegraph-hub`, not a Dokploy-managed Compose application. Do not point
Dokploy's source deploy at it: that would create a second Compose project with the
same container names and ports.

## Workflow

`.github/workflows/deploy-codegraph.yml` runs on pushes to `main` that touch the
engine, UI, or `deploy/docker/**`, and on manual dispatch. It:

1. checks out the pushed `main` commit;
2. joins the tailnet from a fresh GitHub-hosted runner using a Tailscale OAuth client;
3. SSHes into the hub as `root` and streams `deploy/docker/deploy-codegraph.sh` over
   stdin; and
4. the script fetches `origin/main`, verifies no tracked local edits exist, resets the
   hub checkout, rebuilds/recreates Compose services, and verifies `codegraph-mcp`
   stays running.

The hub checkout is at `/opt/codegraph-hub`; there is no script file to install on
the host. The workflow streams the script from the checked-out repository, so the
script always matches the commit being deployed and a `git reset --hard` cannot
change a script that is already running.

No self-hosted runner is used. The public fork should not run untrusted pull requests
on a tailnet runner with deploy credentials.

Manual dispatch forces a rebuild even when the hub is already at the same commit.

## One-time secrets

Open GitHub: `Settings -> Secrets and variables -> Actions` in
`Interstellar-code/codegraph` (`https://github.com/Interstellar-code/codegraph/settings/secrets/actions`).
If the repository is later moved to an organization, repeat this in the new organization;
no workflow change is needed.

Add these repository secrets:

- `TAILSCALE_OAUTH_CLIENT_ID`
- `TAILSCALE_OAUTH_SECRET`
- `HUB_DEPLOY_SSH_KEY`
- `HUB_SSH_KNOWN_HOSTS`

### Tailscale OAuth client

1. In Tailscale admin, open **Settings -> OAuth clients -> New client**.
2. Give it the `auth_keys` scope and the tag `tag:ci`.
3. Ensure the tailnet ACL allows `tag:ci` to reach the hub over TCP 22 (and allows the
   runner to reach the tailnet). The workflow action also pings
   `interstellar-llm.tailc8d717.ts.net` to verify connectivity.
4. Put the client ID and secret into the two `TAILSCALE_OAUTH_*` secrets.

### Hub SSH key and host key

Create a dedicated key locally (do not reuse a personal key):

```bash
ssh-keygen -t ed25519 -f ~/.ssh/codegraph-hub-deploy -N ""
```

Install only the public half on the hub:

```bash
ssh root@interstellar-llm.tailc8d717.ts.net \
  "mkdir -p /root/.ssh && cat >> /root/.ssh/authorized_keys" \
  < ~/.ssh/codegraph-hub-deploy.pub
```

Put the private key file contents into `HUB_DEPLOY_SSH_KEY`. The host is verified as
`interstellar-llm.tailc8d717.ts.net` via Tailscale; confirm that name and IP before
installing the key.

From a machine already trusted on the tailnet, obtain the host key and verify its
fingerprint with your known hub fingerprint:

```bash
ssh-keyscan -t ed25519 interstellar-llm.tailc8d717.ts.net
```

Paste that output into `HUB_SSH_KNOWN_HOSTS`. The workflow uses
`StrictHostKeyChecking=yes`, so a changed or missing host key fails the deploy instead
of silently trusting a new one.

## Host prerequisites

The hub must already have:

- a git checkout at `/opt/codegraph-hub` whose `origin` is
  `https://github.com/Interstellar-code/codegraph.git`;
- `docker compose` and permission to access the Docker daemon as `root`;
- `flock` and writable `/var/lock` and `/var/log`;
- untracked runtime files `deploy/docker/.env`, `deploy/docker/repos.txt`, and
  `deploy/docker/ts-state/`.

Nothing needs to be installed on the hub: the workflow streams
`deploy/docker/deploy-codegraph.sh` over SSH stdin, so the script always matches the
commit being deployed.

The script refuses to run if tracked files have local changes, and it never cleans
untracked runtime files. The existing `repos.txt` and `ts-state` remain in place
across a reset.

## Verify a deploy

The hub SSH target is `root@interstellar-llm.tailc8d717.ts.net` (Tailscale address
`100.73.135.51`), not the older `codegraph-hub` tailnet name.

- The GitHub Actions run should end green.
- On the hub: `docker inspect --format '{{.State.Running}}' codegraph-mcp` should be
  `true`; the script also prints the previous and new commit hashes.
- `codegraph status` does not report a commit hash; use the deployment log at
  `/var/log/codegraph-deploy.log` and the git commit on the hub for traceability.

## Rollback

Redeploy a known-good commit by running the same script on the hub with
`CODEGRAPH_HOME` pointing at a checkout at that commit, or revert the offending commit
on `main` and let the workflow deploy the reverted `main`. Never bypass the tracked
change check on the hub.
