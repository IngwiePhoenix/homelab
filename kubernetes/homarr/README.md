# Homarr

Homarr is deployed from the upstream `homarr` Helm chart. The chart version is pinned in [`helm-release.yaml`](./helm-release.yaml); the image repository and tag intentionally come from that chart's defaults and `appVersion`.

- [Chart README for the pinned release](https://github.com/homarr-labs/charts/blob/homarr-8.46.0/charts/homarr/README.md)
- [Complete chart values for the pinned release](https://github.com/homarr-labs/charts/blob/homarr-8.46.0/charts/homarr/values.yaml)
- [Homarr single sign-on documentation](https://homarr.dev/docs/advanced/single-sign-on/)
- [Homarr Kubernetes integration documentation](https://homarr.dev/docs/integrations/kubernetes/)
- [Homarr documentation](https://homarr.dev/docs/)

## Existing cluster integrations

### Authentication: VoidAuth OIDC

Homarr uses native OIDC against the existing VoidAuth instance at `https://auth.birb.it/oidc`. OIDC clients are created manually in the VoidAuth GUI; this component does not modify the VoidAuth deployment or provision clients automatically.

Create an OIDC application in VoidAuth with these settings:

| VoidAuth field | Value |
| --- | --- |
| Display name | Homarr |
| Client ID | Choose one; copy it to the Secret below |
| Client secret | Generate one in VoidAuth; copy it to the Secret below |
| Authentication method | Client Secret Post |
| Response type | `code` |
| Grant type | `authorization_code` (refresh token may remain enabled if offered) |
| Redirect URL | `https://homarr.birb.it/api/auth/callback/oidc` |
| Skip consent | Optional; enable for a smoother sign-in |
| Require MFA | Recommended; enable to enforce MFA for this client |
| Groups | Leave unrestricted unless you want VoidAuth to limit which users may sign in |

Homarr requests `openid email profile groups` and reads the `groups` claim. If you want Homarr to synchronize group membership, request the `groups` scope in VoidAuth and use matching group names in Homarr. You can also disable Homarr-side synchronization with `AUTH_OIDC_GROUPS_LOCAL_MANAGEMENT=true` and manage memberships locally.

#### OIDC Secret

[`oidc-creds.sops.yaml`](./oidc-creds.sops.yaml) is a deliberately empty Secret template. Fill in the client ID and secret from the VoidAuth GUI, then encrypt its `stringData` with the repository's root `.sops.yaml` age recipient **before enabling this component in the root Kustomization**.

For example, from the repository root:

```sh
cp kubernetes/homarr/oidc-creds.sops.yaml kubernetes/homarr/oidc-creds.yaml
# Edit oidc-creds.yaml and fill in client-id and client-secret.
sops --encrypt --input-type yaml --output-type yaml \
  kubernetes/homarr/oidc-creds.yaml \
  > kubernetes/homarr/oidc-creds.sops.yaml
rm kubernetes/homarr/oidc-creds.yaml
```

The raw filename is ignored by [`.gitignore`](./.gitignore). Commit only the encrypted `oidc-creds.sops.yaml`. The Flux Kustomization already has SOPS decryption configured. Do not activate Homarr while the template still contains empty values.

The Helm chart reads the resulting Secret named `homarr-oidc-creds`, using keys `client-id` and `client-secret`.

### Database: shared PostgreSQL

Homarr uses the existing EasyMile PostgreSQL operator and the `default-cluster-instance` engine configuration:

- Database: `homarr`
- Database resource: `homarr-db`
- Role resource: `homarr-db-user`
- Operator-generated source Secret: `homarr-db-creds`

The operator-generated Secret `homarr-db-creds` already contains a ready-to-use `POSTGRES_URL`. The HelmRelease references that key directly through `envSecrets.dbCredentials`; no ESO adapter, copied Secret, or Kubernetes-provider ServiceAccount is needed.

The operator also provides `POSTGRES_URL_ARGS`, which appends the connection parameters configured on the EasyMile engine and role. The current `default-cluster-instance` has no `uriArgs` configured, so this deployment uses the plain `POSTGRES_URL`. If connection URI parameters are added to the engine configuration later, switch `dbUrlKey` to `POSTGRES_URL_ARGS`.

The HelmRelease keeps the Reloader annotation on the Deployment, so a PostgreSQL operator password rotation updates the referenced Secret and causes Homarr to restart with the new URL.

There is no Homarr database PVC: PostgreSQL owns persistence on the existing cluster storage.

### Encryption key

Homarr still requires `SECRET_ENCRYPTION_KEY` even with PostgreSQL. [`credentials.yaml`](./credentials.yaml) generates a random value, hashes it to a 64-character hexadecimal key, and stores it in the immutable `homarr-creds` Secret.

**Back up `homarr-creds` together with the PostgreSQL database.** Losing or changing this key can make encrypted values in the database unreadable. The ExternalSecret uses `creationPolicy: Orphan` so pruning the generator does not automatically delete the key.

### Ingress and runtime

The existing Traefik `IngressRoute` serves `homarr.birb.it` on `websecure`, using the configured wildcard TLS store. The chart Service remains ClusterIP on its default port `7575`.

No new LoadBalancer, certificate, or storage class is introduced.

## Helm values in use

Only values that differ from chart defaults or represent an intentional cluster integration are set explicitly:

| Helm value | Setting | Reason |
| --- | --- | --- |
| `database.type` | `postgresql` | Use the existing PostgreSQL cluster instead of SQLite. |
| `env.TZ` | `Europe/Berlin` | Cluster-local timezone. |
| `env.AUTH_PROVIDERS` | `oidc` | Use VoidAuth as the only login provider. |
| `env.AUTH_OIDC_ISSUER` | `https://auth.birb.it/oidc` | Existing VoidAuth issuer. |
| `env.AUTH_OIDC_AUTO_LOGIN` | `true` | Send users directly to SSO. |
| `env.AUTH_OIDC_SCOPE_OVERWRITE` | `openid email profile groups` | Request identity and group membership. |
| `env.AUTH_OIDC_GROUPS_ATTRIBUTE` | `groups` | Match VoidAuth's groups claim. |
| `env.AUTH_OIDC_TOKEN_ENDPOINT_AUTH_METHOD` | `client_secret_post` | Match the VoidAuth GUI client's authentication method. |
| `env.AUTH_LOGOUT_REDIRECT_URL` | `https://auth.birb.it` | Return to BirbAuth after local logout. |
| `envSecrets.authOidcCredentials` | `homarr-oidc-creds` | Consume OIDC credentials supplied through SOPS. |
| `envSecrets.dbCredentials` | `homarr-db-creds` / `POSTGRES_URL` | Consume EasyMile's generated connection URL directly. |
| `envSecrets.dbEncryption` | `homarr-creds` | Persist the encryption key independently of Helm values. |
| Flux `postRenderers` | Deployment annotation for Reloader auto | Restart on Secret changes, including DB password rotation. |
| `resources` | 100m/512Mi requests; 1 CPU/1Gi limits | Initial resource budget; tune from observed usage. |

The chart defaults are intentionally retained for `replicaCount: 1`, `strategyType: RollingUpdate`, database migrations, the ClusterIP Service, port `7575`, and liveness/readiness probes. The chart's default image repository and tag are also retained, keeping the image coupled to the pinned chart's `appVersion`.

## Other documented chart values and why they are not enabled

The pinned upstream [`values.yaml`](https://github.com/homarr-labs/charts/blob/homarr-8.46.0/charts/homarr/values.yaml) is the exhaustive, version-matched reference. The following options are the most relevant when extending this deployment:

### Authentication

- `env.AUTH_SESSION_EXPIRY_TIME` changes the Homarr session lifetime (default `30d`).
- `env.AUTH_COOKIE_PREFIX` changes the cookie prefix (default `homarr`).
- `env.AUTH_OIDC_GROUPS_LOCAL_MANAGEMENT` disables group synchronization and lets Homarr admins manage memberships locally; it remains false so VoidAuth stays authoritative.
- `env.AUTH_OIDC_FORCE_USERINFO` forces profile retrieval from the OIDC UserInfo endpoint; it is not needed for the current VoidAuth configuration.
- `envSecrets.authLdapCredentials` and `env.AUTH_LDAP_*` configure LDAP instead of OIDC. LDAP is not enabled because VoidAuth already provides OIDC.
- Dangerous OIDC account/credentials linking is deliberately left disabled.

### Database and persistence

- `database.type` supports `sqlite`, `mysql`, and `postgresql`; this deployment selects PostgreSQL.
- `envSecrets.dbCredentials` references the EasyMile-generated Secret key containing the PostgreSQL connection URL.
- `envSecrets.dbEncryption` references the required encryption key Secret.
- `persistence.homarrDatabase` is for SQLite's `/appdata` database PVC. It remains disabled because PostgreSQL owns the database persistence.
- `database.migrationEnabled` remains at its default `true` so Homarr can manage schema migrations.

### Kubernetes integration and security

The chart's `rbac.enabled` remains **disabled**. The Kubernetes integration is a read-only cluster inventory view; it does not deploy, restart, edit, or delete workloads. It can show pods, services, ingresses, nodes, ConfigMaps, Secrets, namespaces, and persistent volumes/claims. Metrics Server is optional: without it, resource inventory and reserved capacity are still available, but live CPU/memory usage is not.

Be aware that chart 8.46.0's built-in ClusterRole grants cluster-wide `get/list/watch` access to Secrets as well as ConfigMaps, pods, services, PVCs, namespaces, PVs, nodes, deployments, ingresses, and metrics. Although the verbs are read-only, `get/list/watch` on Secrets exposes the Secret data to Homarr. That is a substantial credential exposure, so this component does not enable it. If you later decide you want the Kubernetes overview, create a custom least-privilege RBAC policy that omits Secrets rather than enabling the chart's broad default RBAC.

Other Kubernetes/runtime values:

- `securityContext` and `podSecurityContext` can set container/pod security options. They are left at chart defaults until the image's writable paths and runtime UID are validated.
- `nodeSelector`, `affinity`, and `tolerations` are available, but no scheduling override is needed in this arm64-only cluster.
- The chart template currently hard-codes `ENABLE_DOCKER=false`; there is no documented value to turn on Docker integration.

### Certificates

- `persistence.homarrTrustedCerts` supports certificates supplied by ConfigMap, Secret, or an existing Secret. It is not enabled because the cluster's wildcard TLS certificate is for inbound Traefik traffic, not a CA bundle Homarr should trust for outbound connections.

### Scaling, health, and networking

- `autoscaling.enabled`, `minReplicas`, and `maxReplicas` are available, but one replica is appropriate for this initial deployment.
- `resources`, `livenessProbe`, and `readinessProbe` can be tuned; only resources are overridden currently.
- `podAnnotations` and `podLabels` allow metadata to be attached to the pod.
- `hostAliases` can add static entries to `/etc/hosts`, and `additionalObjects` can render extra Kubernetes objects.
- Chart-native `ingress.*` and `httproute.*` remain disabled because this repository uses a Traefik `IngressRoute`.
- `service.*` and `containerPorts.*` remain at their ClusterIP/7575 defaults.

## Changing the deployment later

Edit the values under `spec.values` in [`helm-release.yaml`](./helm-release.yaml). Prefer leaving upstream defaults out of the file: it keeps local deviations obvious and allows chart upgrades to carry their defaults forward.

The app currently uses `homarr.birb.it`. When promoting it to `home.birb.it`, update both [`ingressroute.yaml`](./ingressroute.yaml) and the redirect URL in [`oidc-creds.sops.yaml`](./oidc-creds.sops.yaml), then update the corresponding redirect URL in the VoidAuth GUI.
