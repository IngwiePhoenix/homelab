# Arcane

Arcane is deployed as a manager-only service in Kubernetes. It does not mount a
Docker socket and has no local Docker engine enabled. Each Docker host runs the
upstream Arcane Agent and opens an outbound connection to the Manager.

- Manager UI: https://arcane.birb.it (Traefik `websecure`, home network only)
- Manager endpoint for agents: https://arcane.birb.it
- Manager data: `arcane-pvc` (`local-bunker`)
- Manager image: `ghcr.io/getarcaneapp/manager:v3.2.0`

The upstream manager image supports Linux ARM64. The generated manager
encryption key and static API key are stored in the immutable `arcane-env`
Secret. External Secrets Operator creates them on first reconciliation; they
are not committed to Git. Back up the `arcane-env` Secret together with the
PVC. Losing the encryption key can make encrypted Arcane values unusable.

## Activating the component

This component is deliberately staged and is not referenced from
`kubernetes/kustomization.yaml`. When the bootstrap prerequisites below are
ready, add `- arcane/flux.yaml` to that root Kustomization.

Do not add it before confirming the endpoint and Valkey source-secret settings
below. No changes to the root Kustomization are included in this PR.

## First login and Docker agents

After Flux has reconciled the component, get Arcane's one-time initial admin
password from the data volume:

```sh
kubectl exec -n arcane deploy/arcane-app -- cat /app/data/initial-admin-password
```

Sign in at https://arcane.birb.it and change the password. Then open
**Agents → Add Agent** once for each Docker host and run the generated
configuration on that host. Use the generated command/Compose file rather
than reusing one enrollment token between hosts. The agents connect outbound;
they do not need an inbound listener exposed.

The manager has `ARCANE_LOCAL_DOCKER_ENABLED=false`, so it never needs access
to a Kubernetes node's Docker socket.

## Git-to-Arcane-to-Docker flow

Agent enrollment alone does not create a Git deployment. Configure Arcane Git
Sync once after both agents have joined:

1. Under **Git Syncs → Git Repositories**, add
   `https://github.com/IngwiePhoenix/homelab`. Configure credentials only if
   your repository access policy requires them.
2. Under **Git Syncs → Add Sync**, select the first agent and create a **Pull**
   sync from branch `master`.
3. Set the Compose file path to
   `docker/traefik-kop/compose.yaml`, with the sync/project name
   `traefik-kop`. Enable **Auto Sync** and **Redeploy After Sync**, then
   choose the desired interval.
4. Repeat the Pull sync for the second agent. Keep both projects on the same
   branch and Compose path.

The global `VALKEY_PASSWORD` variable is synced to both agents independently
of these project syncs. Arcane resolves it from the agent's `.env.global`
when it deploys the Git-synced Compose project. This keeps the password out of
the repository while Flux remains responsible for Kubernetes workloads.

See the upstream [Arcane Git Sync guide](https://getarcane.app/docs/docker/git-sync)
for repository authentication and sync options.

## Kubernetes-to-Docker secret synchronization

The existing `docker/traefik-kop/compose.yaml` already consumes
`VALKEY_PASSWORD` through `${VALKEY_PASSWORD}` as `REDIS_PASS`. This
component reconciles that variable into Arcane using its global Variables API:

1. Every five minutes, the sync CronJob reads the source Kubernetes Secret.
2. It creates or updates the Arcane variable `VALKEY_PASSWORD`, marks it as
   **Secret**, disables container-wide injection, and scopes it to all agents.
3. Arcane distributes the value to each enrolled agent's `.env.global`, where
   Compose can substitute it into the existing project file.
4. The job explicitly requests a variable sync every run, so an agent that was
   offline during a prior sync receives the current value after it reconnects.

The sync job never writes the Valkey password to its logs, its ConfigMap, or
its own environment. It reads the value directly from the Kubernetes API and
sends it to Arcane over the in-cluster ClusterIP Service. Kubernetes RBAC
grants its ServiceAccount `get` access to exactly one source Secret and
`get/patch` access to its own non-sensitive sync-state ConfigMap. The
CronJob-to-Manager leg uses HTTP within the cluster network; the Manager-to-Agent
connection uses Arcane's authenticated outbound agent tunnel.

### Valkey source Secret

The defaults follow the existing Traefik-Kop node DNS names and the repository's
KRO Valkey resource graph naming rule. The job expects:

- Namespace: `traefik-ingress`
- Secret: `traefik-auth`
- Data key: `password`

That is the generated Secret if the KRO `Valkey` resource is named `traefik`.
The CRD template produces `<resource-name>-auth`, with the main user password
stored under `password`. The current Git-tracked `traefik/ingress` Kustomization
does not declare this Valkey resource, so the exact live Secret name has not
been verified from Git. Before enabling the component, confirm it with
`kubectl -n traefik-ingress get secret traefik-auth` (or inspect the live
Valkey resource). If it uses a different name or namespace, update the
`resourceNames` entry in `arcane-secret-sync-rbac.yaml` and the corresponding
`VALKEY_SECRET_*` environment values in `arcane-secret-sync-cronjob.yaml`.

The variable is scoped to all Arcane agents so both Docker hosts receive it,
including agents enrolled later. If unrelated agents are added to this Arcane
instance in the future, they will receive this variable too; use explicit
agent scoping if that topology changes.

### Host-side file permissions

Arcane stores secret variables encrypted in its database. It writes their
values as plaintext to each agent's `.env.global` file for Compose
interpolation. Protect the host's Arcane projects directory and that file with
host-level permissions (for example, make the project directory private to
the Docker/Arcane service account). Keep it out of backups or support bundles
that are not protected to the same standard.

The static API key used by the sync job is an admin key because Arcane exposes
`ARCANE_ADMIN_STATIC_API_KEY` as its declarative automation credential. It
is generated by External Secrets Operator, stored in the namespace-local
`arcane-env` Secret, and only passed to the Manager and the sync job. Treat
that Secret as a highly privileged credential.

## Maintenance

The Arcane Manager version is pinned and Renovate-managed. Keep the Manager
and Agent versions aligned when upgrading agents; use the configuration
snippet generated by Arcane after an upgrade.

To change the Arcane hostname, update both `ARCANE_APP_URL` in
`deployment.yaml` and the host rule in `ingressroute.yaml` before
reconciling.
