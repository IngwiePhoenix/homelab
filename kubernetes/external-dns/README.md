# ExternalDNS

This component is deliberately staged and is **not** referenced from
`kubernetes/kustomization.yaml`. Flux will not install it until that root
resource list is changed after Technitium and its credentials are ready.

## Discovery and publication

The controller watches three Kubernetes sources:

- **Traefik IngressRoutes** (`traefik-proxy`): every route needs an
  `external-dns.kubernetes.io/target` annotation because these CRDs do not
  publish a load-balancer address in status. Existing internal `birb.it`
  routes, including the internal Traefik dashboard route, use
  `10.10.10.10`. Routes managed by the separate
  `kubernetes/external` Traefik instance are intentionally not annotated;
  give them their actual public target once that address is established.
- **Standard Kubernetes Ingresses** (`ingress`): ExternalDNS reads each
  Ingress hostname and its `.status.loadBalancer.ingress` target. The internal
  Traefik provider has `publishedService.enabled: true`, so it copies the
  internal Traefik LoadBalancer address into Ingress status. This covers the
  three Ingresses created by Piped's chart: `piped.birb.it`,
  `pipedapi.birb.it`, and `pipedproxy.birb.it`.
- **LoadBalancer Services** (`service`): discovery is restricted to Services
  whose `spec.type` is `LoadBalancer`. Add both a hostname and an explicit
  target if the Service's status does not provide the desired address. The
  existing `filex-protocols-svc` is published as
  `filex-protocols.birb.it` at `10.10.10.11`.

The current instance is filtered to `birb.it`. TXT ownership uses owner ID
`homelab` and prefix `external-dns-` to keep ownership records separate
from application TXT records.

For a new Traefik IngressRoute, add this under `metadata.annotations`:

```yaml
external-dns.kubernetes.io/target: "10.10.10.10"
```

For a LoadBalancer Service, add both a hostname and its intended target:

```yaml
external-dns.kubernetes.io/hostname: service-name.birb.it
external-dns.kubernetes.io/target: "10.10.10.20"
```

For a standard Kubernetes Ingress, ensure its host is in the configured
domain filters and that its ingress controller populates
`.status.loadBalancer.ingress`. For the internal Traefik class this is
provided by `providers.kubernetesIngress.publishedService.enabled`.

## Multiple domains and zones

The current Technitium webhook release (`v2.0.3`) has one required
`ZONE` setting. It uses that single zone when it lists existing records and
checks zone readiness. `DOMAIN_FILTERS` is a semicolon-separated allow-list
returned to ExternalDNS; it does **not** configure multiple authoritative
Technitium zones. Keep the ExternalDNS `domainFilters` and webhook
`DOMAIN_FILTERS` aligned, and only include names served by the configured
`ZONE`.

### Multiple suffixes inside one authoritative zone

For example, to keep `birb.it` as the one Technitium zone while limiting
publication to two subdomains, change the Helm values to:

```yaml
domainFilters:
  - apps.birb.it
  - services.birb.it
```

Set the webhook environment variables in the same HelmRelease to:

```yaml
- name: ZONE
  value: birb.it
- name: DOMAIN_FILTERS
  value: "apps.birb.it;services.birb.it"
```

The suffixes must belong to the authoritative `birb.it` zone. Add each
new suffix to **both** places. Include `birb.it` in both lists as well if
the zone apex itself should be managed.

### Additional independent authoritative zones

A separate zone such as `example.net` needs its own ExternalDNS/webhook
instance. Do not simply add `example.net` to the current
`domainFilters`/ `DOMAIN_FILTERS` while `ZONE` remains `birb.it`:
the webhook reads only the configured `ZONE`, so it would not correctly
reconcile records across both zones.

To add another zone:

1. Create the authoritative zone (for example, `example.net`) in Technitium.
2. Copy `helm-release.yaml` to a new file, for example
   `helm-release-example-net.yaml`. Give the HelmRelease a unique metadata
   name (for example, `external-dns-example-net-helmrelease`) and a unique
   `releaseName` (for example, `external-dns-example-net`). It can use the
   existing `external-dns` target namespace and the same
   `technitium-creds` Secret.
3. In that copy, set `domainFilters: [example.net]`, set webhook
   `ZONE: example.net`, and set webhook `DOMAIN_FILTERS: example.net`.
   Give it a unique TXT owner ID and prefix, such as
   `homelab-example-net` and `external-dns-example-net-`.
4. Add the new HelmRelease file to this directory's `kustomization.yaml`
   and add a matching HelmRelease entry to the `healthChecks` list in
   `flux.yaml`.
5. Add the desired hostnames / targets to the relevant Kubernetes resources.
   The new controller will only publish names matching its own domain filter.

Each instance should have non-overlapping domain filters and its own TXT
owner ID. This lets several instances watch the same Kubernetes sources
without claiming one another's records.

## Enabling after Technitium is installed

1. Create the authoritative `birb.it` zone in Technitium DNS and make its
   HTTPS API endpoint reachable from the cluster. The webhook requires HTTPS
   (normally port `53443`) and validates the server certificate. For a private
   CA, mount its PEM bundle and configure `TECHNITIUM_CA_BUNDLE_FILE`; do not
   disable TLS verification.
2. Create a dedicated Technitium user named `external-dns-webhook` and grant
   it membership in the DNS admin group, as described in the
   [webhook credential guide](https://github.com/djr747/external-dns-technitium-webhook/blob/v2.0.3/docs/CREDENTIALS_SETUP.md).
3. Replace the placeholder `TECHNITIUM_URL` in `helm-release.yaml` with
   the actual HTTPS API URL. For an in-cluster Technitium service, use its
   stable Service DNS name and ensure the TLS certificate covers that name.
4. Create `kubernetes/external-dns/technitium-creds.yaml` with this Secret
   structure, then encrypt it with SOPS and rename it to
   `technitium-creds.sops.yaml`:

   ```yaml
   apiVersion: v1
   kind: Secret
   metadata:
     name: technitium-creds
     namespace: external-dns
   type: Opaque
   stringData:
     username: external-dns-webhook
     password: REPLACE_WITH_THE_GENERATED_PASSWORD
   ```

   ```sh
   sops --encrypt --in-place kubernetes/external-dns/technitium-creds.yaml
   mv kubernetes/external-dns/technitium-creds.yaml kubernetes/external-dns/technitium-creds.sops.yaml
   ```

   The component-local `.gitignore` excludes this plaintext staging file.
   Commit only the encrypted file and add `technitium-creds.sops.yaml` to
   this directory's `kustomization.yaml` resources list.
5. If Technitium uses a private CA, create a ConfigMap containing the CA PEM
   bundle in namespace `external-dns`, add `TECHNITIUM_CA_BUNDLE_FILE` to
   `provider.webhook.env`, and mount the ConfigMap using the Helm chart's
   `provider.webhook.extraVolumeMounts` and `extraVolumes` values.
6. Only after the URL, credentials, zone, and optional CA bundle are ready,
   add `- external-dns/flux.yaml` to `kubernetes/kustomization.yaml`.
   This is intentionally a manual, final activation step.
7. Review the dry-run output. Once it is correct, remove `dry-run: true`
   from `extraArgs` to allow records to be written.

The policy is initially `upsert-only`, which prevents ExternalDNS from
deleting records. Keep it that way unless full synchronization and deletion
of records it owns are explicitly desired.

## Versions and architecture

The ExternalDNS Helm chart is pinned to `1.24.0` (controller `v0.24.0`).
The Technitium webhook image is pinned to `v2.0.3`; its release publishes a
`linux/arm64` image. Both versions are explicitly pinned for Renovate.
