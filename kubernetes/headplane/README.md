# Headplane

This component runs Headplane in the cluster and connects to the Headscale
HTTP API on the dedicated external VPS. It does not deploy Headscale, join the
cluster to the VPN, or mount/manage the VPS filesystem, Docker socket, or
process.

This is Headplane's remote / limited setup. Machines, users, auth keys and
ACLs are managed through the Headscale API. Headplane cannot show or edit
settings that require reading Headscale's local config file, including DNS
settings and OIDC sign-in restrictions, because that file intentionally stays
on the VPS. The VPS Headscale API should be reachable from the cluster over
HTTPS; Headscale 0.27.0 or newer is required.

## Configure before activating

1. Copy `config.example.yaml` to `config.yaml`.
2. Replace `headscale.url` with the HTTPS URL of the VPS Headscale HTTP API
   and `headscale.api_key` with an API key generated on that VPS using
   `headscale apikeys create`.
3. Generate a new 32-character session secret with
   `openssl rand -hex 16` and replace `server.cookie_secret`.
4. Encrypt the Secret manifest using the repository's root `.sops.yaml`
   rules, then rename it:

   ```sh
   sops --encrypt --in-place config.yaml
   mv config.yaml config.sops.yaml
   ```

   The component-local `.gitignore` excludes the plaintext `config.yaml`.
   Commit only `config.sops.yaml`; never commit the plaintext file.
5. Add `- config.sops.yaml` to the resources in this component's
   `kustomization.yaml`.
6. Confirm `headplane.birb.it` is the desired internal hostname.
7. When ready, add `- headplane/flux.yaml` to the Apps section of
   `kubernetes/kustomization.yaml`.

The Flux entry is intentionally not added to the root inventory in this PR,
so the deployment will not be reconciled until it is explicitly enabled.

Headplane is routed internally through Traefik's `websecure` entrypoint at
`https://headplane.birb.it/admin`. The `server.base_url` value intentionally
omits the `/admin` path prefix.

Headplane's Docker, Kubernetes, and process integrations are intentionally
left disabled because Headscale runs on a separate VPS. No Headscale config
file is mounted, so API-backed features work but local-config-dependent
settings such as DNS and OIDC sign-in restrictions remain unavailable.
