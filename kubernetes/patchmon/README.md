# PatchMon

PatchMon is installed as a single server in the `patchmon` namespace. PostgreSQL uses the shared EasyMile instance and Valkey is provisioned through the cluster's Kro RGD.

## Prepare VoidAuth before enabling Flux

The server is configured to use the VoidAuth issuer `https://auth.birb.it/oidc`, with client ID `patchmon` and callback URL:

`https://patchmon.birb.it/api/v1/auth/oidc/callback`

Generate the client secret before the application is reconciled. The namespace and External Secrets generator can be applied independently; the new Flux entry is intentionally not added to `kubernetes/kustomization.yaml` in this change.

```sh
kubectl apply -f kubernetes/patchmon/namespace.yaml \
  -f kubernetes/patchmon/credentials.yaml
kubectl wait --for=condition=Ready externalsecret/patchmon-creds \
  -n patchmon --timeout=2m
kubectl get secret patchmon-creds -n patchmon \
  -o jsonpath='{.data.OIDC_CLIENT_SECRET}' | base64 -d
```

Copy the generated value into a new OIDC application in VoidAuth:

- Client ID: `patchmon`
- Client secret: the generated `OIDC_CLIENT_SECRET` above
- Redirect URI: `https://patchmon.birb.it/api/v1/auth/oidc/callback`
- Grant type: `authorization_code`
- Response type: `code`
- Client authentication: `client_secret_basic` (VoidAuth's default)
- Scopes: `openid email profile groups`

Create a VoidAuth security group named **`patchmon-admins`** and add the users who should receive PatchMon's `admin` role. VoidAuth includes user group memberships in the OIDC `groups` claim when the `groups` scope is requested. PatchMon compares group names case-insensitively. In the VoidAuth OIDC application's separate **Groups / Allowed Groups** setting, leave the list empty unless you also want to restrict which users may sign in to PatchMon; that setting is an access gate, not the PatchMon role mapping. The deployment sets `OIDC_SYNC_ROLES=true` and `OIDC_ADMIN_GROUP=patchmon-admins`, so membership grants the `admin` role at login and role changes are synchronized on subsequent logins. Leave the separate `OIDC_SUPERADMIN_GROUP` unset: PatchMon's first OIDC user is bootstrapped as `superadmin`, and this avoids downgrading that initial account. Other users default to `user`.

VoidAuth in this repository has email verification enabled and emits the OIDC `email_verified` claim. PatchMon deliberately requires a verified email before it auto-creates or links a user, so make sure the VoidAuth account has completed email verification. Local username/password authentication is disabled (`OIDC_DISABLE_LOCAL_AUTH=true`); the login page redirects to OIDC. After the VoidAuth application and group are ready, add `- patchmon/flux.yaml` to the Apps section of `kubernetes/kustomization.yaml` to activate the deployment. That root file is deliberately left untouched by this PR so there is time to finish OIDC registration first.

The `patchmon-creds` Secret is generated in-cluster by External Secrets and is not stored in Git. Its other entries supply PatchMon's JWT, session, and AI-encryption keys. The PostgreSQL operator-generated `patchmon-db-creds` Secret already contains the complete `POSTGRES_URL` DSN; PatchMon consumes that value directly as `DATABASE_URL`.

## Network and storage

The web UI, API, agent connections, and interactive terminal/WebSocket traffic all use the HTTP service on port `3000`, routed internally through Traefik at `https://patchmon.birb.it`. PatchMon has no separate inbound non-HTTP service to publish. The optional `guacd` sidecar for browser RDP shares the pod network namespace and binds only to `127.0.0.1:4822`; it is intentionally not exposed through a Service or LoadBalancer.

The only PVC stores PatchMon's SSH `known_hosts` pins across pod replacement. PostgreSQL and Valkey persist their own data through the existing cluster-managed storage.
