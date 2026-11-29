# OpenBao

OpenBao is the secrets authority for Kubernetes workloads and Docker hosts.
This deployment uses the KubeBao OpenBao Operator to manage the server
lifecycle instead of managing a hand-built StatefulSet. It follows the
repository's split-component layout: `install/` deploys the Operator, while
`config/` creates the OpenBao cluster and its ESO/Ingress integration.

The Flux resources are `openbao-install` and `openbao-config`, defined together
in `kubernetes/openbao/flux.yaml`. ESO itself is installed independently by
`external-secrets-install`; OpenBao-specific ESO resources live in the OpenBao
`config/` component, not in `external-secrets/config/`.

- UI/API: https://openbao.birb.it
- Internal API: `https://openbao-main-public.openbao.svc:8200`
- Operator: KubeBao OpenBao Operator `0.7.0`, single-tenant mode
- OpenBao server: `2.7.3`
- Storage: Integrated Storage (Raft), three voters
- Data PVCs: three 10Gi `local-bunker` claims
- TLS: operator-managed CA and server certificates
- Seal: operator-managed static auto-unseal
- Bootstrap: native OpenBao self-initialization

## Why the Operator

The Operator now owns the parts that were previously manual or hand-maintained:

- provisioning and reconciling the Raft StatefulSet, services and PVCs;
- initial cluster initialization with OpenBao's native self-init configuration;
- automatic unsealing after pod restarts using its static seal key;
- TLS CA and server certificate provisioning and rotation;
- Raft membership observation and lifecycle operations;
- status conditions, upgrades, and optional backup/restore workflows.

It is installed in single-tenant mode and watches only the `openbao` namespace.
The separate multi-tenant provisioner is not deployed.

## Security profile and seal-key custody

This homelab uses the Operator's `Development` profile because no independent
KMS, HSM or second OpenBao trust service is currently available. Static
auto-unseal is enabled: the Operator generates an immutable 32-byte key in
the Kubernetes Secret `openbao-main-unseal-key` and mounts it into the server
pods.

This removes manual Shamir unsealing after normal restarts, but the key lives
inside Kubernetes and is protected by the cluster's Secret/etcd security
boundary. It is **not** equivalent to a non-static external KMS. Anyone who
can read that Secret (or an unprotected etcd backup) can obtain the seal key.
Restrict Secret and etcd access, enable Kubernetes Secret encryption at rest,
and keep an encrypted copy of the key outside the cluster. Never pre-create,
edit, replace or delete the Operator-owned Secret; a replacement key cannot
decrypt the existing Raft data.

For an off-cluster backup, export the Secret to a protected temporary file
and encrypt it with the existing SOPS/age workflow before storing it outside
the cluster. Never add the plaintext Secret or its base64 data to Git.

The Operator's `Hardened` profile deliberately rejects static sealing. Moving
to that profile requires an independent trust root such as a cloud KMS, KMIP,
HSM, or a separate OpenBao Transit service, plus External/ACME TLS and the
rest of the Hardened contract. That is a separate security improvement, not
something a Kubernetes Secret can substitute for.

## Storage and failure domains

The Operator creates three 10Gi ReadWriteOnce PVCs using the existing
`local-bunker` StorageClass. Its immutable `parameters` remain the same as
before this OpenBao deployment: the provisioner still reads
`local-path-provisioner/uid`, `gid`, and `perm` from PVC annotations for
ordinary workloads.

OpenBao Operator 0.7.0 creates its data PVCs from a StatefulSet claim template
named `data` and does not expose a PVC-annotation override. The
local-path-provisioner's setup script therefore recognizes the resulting
`data-openbao-main-<ordinal>` claim-directory names and sets UID 100, GID
1000, and mode 0700 only for those directories. This is handled during the
provisioner's normal volume setup, before OpenBao mounts the volume. It does
not change the `local-bunker` StorageClass parameters, require a second
StorageClass, or need a privileged OpenBao init container.

After provisioning, verify the claims and backing-directory ownership:

```sh
kubectl -n openbao get pvc
stat -c '%u:%g %a %n' /mnt/bunker/Services/k0s/openbao/data-openbao-main-*
```

The expected owner and mode for each OpenBao data directory are
`100:1000 700`. The backing path is on the shared filesystem mounted at
`/mnt/bunker/Services/k0s`; run `stat` on a node where that filesystem is
mounted.

**Important:** `local-bunker` points to the shared NFS filesystem. Raft has
three voters and can tolerate one voter being unavailable, but all three
still share the NFS storage failure domain. An NFS outage or corrupted shared
storage can therefore take out the whole cluster. For stronger availability
and Raft semantics, move the voter PVCs to independent low-latency block
storage on separate failure domains.

The OpenBaoCluster deletion policy and StatefulSet PVC retention keep the
data claims when the cluster workload is removed. The existing
`local-bunker` StorageClass reclaim policy is unchanged; manually deleting a
PVC can still trigger the provisioner's normal backing-directory cleanup.
Do not delete the OpenBao data PVCs as part of routine maintenance.

## First initialization and human access

The cluster initializes itself on first startup. No `bao operator init`,
Shamir key shares, or manual unseal commands are required.

The self-init configuration:

1. enables KV v2 at `secret/`;
2. enables the `userpass` authentication method;
3. creates the `openbao-admin` policy and an initial `admin` user;
4. enables Kubernetes authentication at `kubernetes/`;
5. enables AppRole authentication at `approle/` for Docker-host Agents;
6. creates the ESO push policy and Kubernetes-auth role.

The Operator's own OIDC/JWT setup is for its short-lived lifecycle credentials
(upgrades, backups and related operations). It is **not** a human login method.
The initial `admin` user is therefore created separately by self-init. Its
64-character password is generated by ESO and temporarily stored in the
`openbao-main-admin-bootstrap` Secret so the native self-init engine can read
it without placing the password in Git or in the OpenBaoCluster custom
resource.

After the cluster is Ready, retrieve that initial password:

```sh
kubectl -n openbao get secret openbao-main-admin-bootstrap \
  -o jsonpath='{.data.password}' | base64 -d
echo
```

Sign in at https://openbao.birb.it and rotate the password immediately.
Self-init is a one-time initialization process. After the cluster is
initialized, the bootstrap password is no longer needed for pod restarts.

To stop ESO from recreating the bootstrap credential after rotating it,
remove the `bootstrap-password-external-secret.yaml` and
`bootstrap-password-generator.yaml` resources from
`kubernetes/openbao/config/kustomization.yaml` and the repository, reconcile
Flux, then manually delete the orphaned `openbao-main-admin-bootstrap` Secret.

OpenBao revokes the native bootstrap root token automatically during
self-initialization. There is no root token stored in Kubernetes.

## ESO integration

ESO is configured to process Vault-compatible `PushSecret` resources and
`ClusterSecretStore` resources. This deployment creates a ClusterSecretStore
named `openbao` that connects to the OpenBao KV v2 mount using:

- TLS verified against `openbao-main-tls-ca`;
- Kubernetes authentication, not a long-lived static token;
- the dedicated `openbao-eso-push` ServiceAccount;
- the `eso-push` policy, which can publish to
  `secret/kubernetes/*` and `secret/docker/*`.

Use `kubernetes/<namespace>/<app>/<secret>` for Kubernetes-side secrets and
`docker/<host>/<app>/<secret>` for values that a Docker host should retrieve.
These paths are relative to the `secret/` KV mount. The ESO identity can write
under these prefixes but does not have OpenBao administrator permissions.

The Kubernetes-auth role uses TokenReview. The OpenBao server ServiceAccount
is bound to `system:auth-delegator`. The Operator projects a short-lived
ServiceAccount token and the cluster CA into the OpenBao container even
though automatic token mounting is disabled. ESO requests a separate
short-lived token with the `openbao` audience when authenticating to
OpenBao.

### Example: push a multi-key database credential

A Kubernetes Secret named `example-app-db-creds` in namespace
`example-app` contains three data keys: `database`, `username`, and
`password`. One PushSecret can write all three properties into the same
OpenBao KV record:

```yaml
apiVersion: external-secrets.io/v1alpha1
kind: PushSecret
metadata:
  name: example-app-db-to-openbao
  namespace: example-app
spec:
  refreshInterval: 1h
  deletionPolicy: None
  secretStoreRefs:
    - name: openbao
      kind: ClusterSecretStore
  selector:
    secret:
      name: example-app-db-creds
  data:
    - match:
        secretKey: database
        remoteRef:
          remoteKey: docker/host-01/example-db
          property: database
    - match:
        secretKey: username
        remoteRef:
          remoteKey: docker/host-01/example-db
          property: username
    - match:
        secretKey: password
        remoteRef:
          remoteKey: docker/host-01/example-db
          property: password
```

All three mappings use the same `remoteKey`; the `property` values become
separate keys in that one KV v2 secret. The resulting record can be read using
`bao kv get -mount=secret docker/host-01/example-db`. This uses the
PushSecret v1alpha1 API shipped with the pinned ESO chart `2.15.0`.

Actual per-application PushSecret resources should live with those
applications; the ClusterSecretStore itself is provisioned here.

## Docker-host OpenBao Agent

Run one OpenBao Agent per Docker host. Each host gets its own AppRole and a
read-only policy restricted to `secret/data/docker/<host>/*`. Do not reuse one
AppRole SecretID across hosts.

The Agent uses AppRole auto-authentication, keeps the renewable OpenBao token
in memory, and renders selected KV v2 fields into files under
`/var/lib/openbao`. There is no Agent listener or token sink in this
file-rendering setup, so application containers do not receive the Agent token.

### 1. Create a host-scoped AppRole

The `approle/` auth method is enabled by self-init. Log in to OpenBao as an
administrator and create a policy and role for each Docker host. Replace
`host-01` with a stable, unique host identifier:

```sh
bao policy write docker-host-01 - <<'HCL'
path "secret/data/docker/host-01/*" {
  capabilities = ["read"]
}
HCL

bao write auth/approle/role/docker-host-01 \
  bind_secret_id=true \
  token_policies="docker-host-01" \
  token_ttl=1h \
  token_max_ttl=4h \
  token_num_uses=0 \
  secret_id_ttl=0 \
  secret_id_num_uses=0

# RoleID is an identifier, not a password.
bao read -field=role_id auth/approle/role/docker-host-01/role-id

# Create a single-use, five-minute wrapping token for initial delivery.
bao write -wrap-ttl=5m -field=wrapping_token -f \
  auth/approle/role/docker-host-01/secret-id
```

The unlimited SecretID TTL/use count lets the Agent re-authenticate after its
token expires and lets the service start after a host reboot. Protect the
resulting SecretID on the Docker host as a long-lived machine credential.
Response wrapping protects its delivery, but does not encrypt the final
SecretID once it is stored locally. Rotate it when the host is rebuilt or
decommissioned, and revoke the old SecretID using its accessor.

Transfer the RoleID and the wrapping token to the Docker host over a secure
provisioning channel. On that host, unwrap the token once and save the raw
SecretID in a tightly permissioned host file that the Agent's numeric UID can read:

```sh
export BAO_ADDR=https://openbao.birb.it
sudo install -d -o root -g root -m 0755 /etc/openbao

# Supply the RoleID and the wrapping token over the secure provisioning channel.
printf '%s' "$OPENBAO_ROLE_ID" | sudo tee /etc/openbao/role-id >/dev/null
umask 077
bao unwrap -field=secret_id "$OPENBAO_SECRET_ID_WRAP" \
  | sudo tee /etc/openbao/secret-id >/dev/null

# Set ownership to the numeric UID/GID used by the OpenBao image.
sudo chown "$OPENBAO_UID:$OPENBAO_GID" /etc/openbao/role-id /etc/openbao/secret-id
sudo chmod 0440 /etc/openbao/role-id
sudo chmod 0400 /etc/openbao/secret-id
```

Keep `/etc/openbao` out of Git and backups that are not encrypted. The raw
SecretID must remain available so Agent can authenticate again after a
container restart; the Agent configuration below disables its default
delete-after-read behavior.

### 2. Configure Agent templates

Create `/etc/openbao/agent.hcl`. This example renders three separate files
from the three-key secret created in the PushSecret example:

```hcl
vault {
  address = "https://openbao.birb.it"
}

auto_auth {
  method {
    type      = "approle"
    mount_path = "auth/approle"

    config = {
      role_id_file_path              = "/etc/openbao/role-id"
      secret_id_file_path            = "/run/secrets/openbao-agent-secret-id"
      remove_secret_id_file_after_reading = false
    }
  }
}

template_config {
  static_secret_render_interval = "5m"
  exit_on_retry_failure         = true
}

template {
  contents = "{{- with secret \"secret/data/docker/host-01/example-db\" -}}{{ .Data.data.database }}{{- end -}}"
  destination = "/var/lib/openbao/example-app/database"
  perms       = "0440"
  backup      = false
  error_on_missing_key = true
}

template {
  contents = "{{- with secret \"secret/data/docker/host-01/example-db\" -}}{{ .Data.data.username }}{{- end -}}"
  destination = "/var/lib/openbao/example-app/username"
  perms       = "0440"
  backup      = false
  error_on_missing_key = true
}

template {
  contents = "{{- with secret \"secret/data/docker/host-01/example-db\" -}}{{ .Data.data.password }}{{- end -}}"
  destination = "/var/lib/openbao/example-app/password"
  perms       = "0440"
  backup      = false
  error_on_missing_key = true
}
```

Keep the server's TLS verification enabled. The public `openbao.birb.it`
endpoint should validate against the Docker host's normal CA trust store; if
you use a private CA instead, mount that CA and configure the Agent's
`vault.ca_cert`. Do not use `tls_skip_verify`.

Agent templates are explicit: each secret path/key that should be rendered
needs a `template` stanza. Agent does not crawl every path allowed by an ACL
and dump it automatically. The policy limits what the host may read; the
templates select what it actually materializes. KV v2 static secrets are
re-fetched on the configured five-minute interval. Template backups are
disabled so a previous secret is not left beside the current file. Add
templates when adding new secrets for that host.

### 3. Run Agent with Docker Compose

Use the official OpenBao image and keep its version aligned with the server.
The Docker host must be able to reach `https://openbao.birb.it`. The
`OPENBAO_UID` and `OPENBAO_GID` values below are the numeric IDs of the
image's default `openbao` user/group; check them with
`docker run --rm --entrypoint id ghcr.io/openbao/openbao:2.7.3`.

Determine the numeric UID/GID of the image's default `openbao` account, then
choose an unused host GID for a dedicated `openbao-secrets` group:

```sh
export OPENBAO_UID="$(docker run --rm --entrypoint id ghcr.io/openbao/openbao:2.7.3 -u openbao)"
export OPENBAO_GID="$(docker run --rm --entrypoint id ghcr.io/openbao/openbao:2.7.3 -g openbao)"
sudo groupadd --system --gid 20000 openbao-secrets
sudo install -d -o "$OPENBAO_UID" -g 20000 -m 2770 /var/lib/openbao/example-app
```

The example uses GID `20000`; choose another unused GID where necessary.
The directory's setgid bit makes newly rendered files inherit the shared
group, while the Agent's `perms = "0440"` keeps them group-readable only.

Example `compose.yaml` for the Agent:

```yaml
services:
  openbao-agent:
    image: ghcr.io/openbao/openbao:2.7.3
    command: ["agent", "-config=/etc/openbao/agent.hcl"]
    restart: unless-stopped
    group_add:
      - "${OPENBAO_SECRET_GID}"
    read_only: true
    tmpfs:
      - /tmp
    cap_drop:
      - ALL
    security_opt:
      - no-new-privileges:true
    volumes:
      - /etc/openbao/agent.hcl:/etc/openbao/agent.hcl:ro
      - /etc/openbao/role-id:/etc/openbao/role-id:ro
      - /var/lib/openbao:/var/lib/openbao
    secrets:
      - openbao-agent-secret-id

secrets:
  openbao-agent-secret-id:
    file: /etc/openbao/secret-id
```

Put `OPENBAO_SECRET_GID=20000` in the Agent Compose project's non-secret
`.env` file. Ensure `agent.hcl` and `role-id` are readable by the image's `openbao`
UID (for example, owned by that UID and mode `0440`); the SecretID file
should be owned by that UID and mode `0400`.
The secret is mounted read-only at
`/run/secrets/openbao-agent-secret-id`. Agent keeps the credential in
memory and re-reads the protected file after a container restart.

Start the Agent and wait until the expected files have been rendered:

```sh
docker compose up -d openbao-agent
until test -s /var/lib/openbao/example-app/database \
   && test -s /var/lib/openbao/example-app/username \
   && test -s /var/lib/openbao/example-app/password; do
  sleep 2
done
```

### 4. Consume the files from another Compose project

For per-service access control, use Compose's file-backed `secrets:` feature.
It takes a host file as its source and mounts it read-only under
`/run/secrets/<secret-name>` in only the services that list that secret:

```yaml
services:
  app:
    image: example/app:latest
    group_add:
      - "${OPENBAO_SECRET_GID}"
    environment:
      # Use these *_FILE settings only if the image supports that convention.
      DB_DATABASE_FILE: /run/secrets/db_database
      DB_USERNAME_FILE: /run/secrets/db_username
      DB_PASSWORD_FILE: /run/secrets/db_password
    secrets:
      - db_database
      - db_username
      - db_password

secrets:
  db_database:
    file: /var/lib/openbao/example-app/database
  db_username:
    file: /var/lib/openbao/example-app/username
  db_password:
    file: /var/lib/openbao/example-app/password
```

The application can alternatively read `/run/secrets/db_database`,
`/run/secrets/db_username`, and `/run/secrets/db_password` directly; Compose
does not convert secret files into environment variables by itself. Some
images support `*_FILE` variables, but that is an image-specific convention.
For file-backed Compose secrets, host file ownership and permissions matter:
Compose's `uid`, `gid`, and `mode` remapping is not implemented for file
sources.

OpenBao Agent refreshes KV v2 files in the host directory, but an application
that reads credentials only at startup may need a restart/reload after a
secret changes. Recreate a container when you need to guarantee that a
file-backed Compose secret is rebound to the latest file. If an application
must observe replacements without container recreation, bind-mount only its
own directory read-only instead:

```yaml
services:
  app:
    image: example/app:latest
    group_add:
      - "${OPENBAO_SECRET_GID}"
    volumes:
      - type: bind
        source: /var/lib/openbao/example-app
        target: /run/openbao-secrets
        read_only: true
        bind:
          create_host_path: false
```

That alternative exposes every file in that app's directory to that service,
so keep one separate directory per app and do not mount the whole
`/var/lib/openbao` tree into application containers. The app must reopen or
reload a file to observe an updated value; Agent does not restart containers
for you.

The files under `/var/lib/openbao` are plaintext on the Docker host. Restrict
directory ownership and backups, use encrypted host storage, do not commit
these files to Git, and avoid mounting a host's entire secret tree into
untrusted containers. Revoke the host's AppRole SecretID when the host is
retired or compromised.

## Raft quorum and recovery

Three voting members require a quorum of two. One voter can be offline while
the other two continue operating; two unavailable voters mean the cluster
cannot commit Raft changes until quorum is restored. Auto-unseal handles
normal pod restarts, but does not make a lost or corrupted storage volume
reappear.

The Operator provides health and Raft lifecycle reconciliation, and supports
Autopilot configuration, scheduled snapshots and restore requests. This
deployment does not yet configure an object-store backup target because no
external S3-compatible destination and credentials have been selected.
Do not consider the cluster protected until you have automated off-cluster
snapshots and tested a restore.

## Migration from the Helm deployment

This PR is a **destructive replacement of the Helm-managed OpenBao workload**,
not a data migration. The old Shamir-sealed Raft data will not be imported by
the new cluster. The new cluster is deliberately named `openbao-main` so its
PVCs do not collide with the old Helm PVCs.

The `openbao` Namespace is owned only by `openbao-install`, so there is one
Flux inventory responsible for it. `openbao-config` depends on the install
Kustomization and therefore applies only after the namespace and Operator
are ready. Do not delete the namespace as part of the teardown, because
that would also delete retained PVCs and Kubernetes Secrets.

After merging:

1. Reconcile the updated root Kustomization. Flux prunes the old HelmRelease,
   HelmRepository, cert-manager CA resources and old Traefik transport/route.
   The Helm uninstall should retain the old StatefulSet data PVCs because the
   previous Helm release used PVC retention.
2. Check the old and new PVCs separately:

   ```sh
   kubectl -n openbao get pvc
   kubectl -n openbao get openbaocluster openbao-main
   kubectl -n openbao get pods
   ```

3. Wait until `OpenBaoCluster/openbao-main` reports Available=True, the
   ClusterSecretStore is Ready, and the new UI/API is reachable.
4. Only after confirming the new cluster, delete the *old Helm-generated PVCs
   by their exact names*. Do not use `kubectl delete pvc --all`, because that
   would also delete the new operator-managed Raft volumes.
5. Retrieve and rotate the initial admin password as described above; then
   remove the temporary bootstrap resources.

No cluster resources or PVCs are deleted by creating this PR. Flux performs
the replacement only after the change is merged and reconciled.
