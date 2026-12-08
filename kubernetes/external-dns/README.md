# ExternalDNS with Technitium

ExternalDNS is deployed through a reusable Kro ResourceGraphDefinition (RGD).
The RGD is the single template for the HelmRelease and Technitium webhook
configuration. Each file in `providers/` creates one independent provider
instance for an authoritative root domain.

This component is deliberately staged and is **not** referenced from
`kubernetes/kustomization.yaml`. Add `- external-dns/flux.yaml` to that
root resource list only after Technitium, its credentials, and the API URL
are ready.

## Layout and reconciliation

- `install/namespace.yaml` creates the shared `external-dns` target namespace
  before credentials and provider instances are applied.
- `install/helm-repo.yaml` keeps the ExternalDNS HelmRepository in
  `flux-system`.
- `install/external-dns-rgd.yaml` defines the `ExternalDNSProvider` API
  and creates a HelmRelease for each instance.
- `providers/<root-domain>.yaml` instantiates that API for one DNS zone.
- `flux.yaml` contains two Flux Kustomizations. The install phase depends on
  Kro; the provider phase waits for the RGD to be installed and also depends
  on the internal Traefik source.

The currently configured provider instance is:

| Instance | Root domain | Technitium zone | TXT owner ID | Credentials Secret |
| --- | --- | --- | --- | --- |
| `external-dns-birb-it` | `birb.it` | `birb.it` | `birb.it` | `technitium-creds` |

Each additional root domain gets its own provider instance, Helm release,
and webhook sidecar in the shared `external-dns` namespace. Instances can
watch the same Kubernetes sources and use the same Technitium server and
credentials; their non-overlapping root-domain filters keep their record
sets isolated.

The earlier example name `example.net` is reserved for documentation use
and is not available for ordinary registration. This PR therefore does not
ship it as an active provider instance. Use the manifest pattern below with
the actual second domain you control. See the
[IANA reserved domains list](https://www.iana.org/domains/reserved).

The RGD uses the supplied `rootDomain` directly as ExternalDNS's
`txtOwnerId`, and uses it for the webhook's `ZONE`, `DOMAIN_FILTERS`,
and ExternalDNS `domainFilters`. This keeps ownership unique per root zone
without requiring a separately maintained owner identifier.

## Provider inputs

Each provider instance requires two fields:

- `rootDomain`: one authoritative Technitium root zone, such as `birb.it`.
- `credentialsSecret`: the name of a Kubernetes Secret containing the
  Technitium API username and password. The Secret must exist in the
  `external-dns` namespace, because that is the HelmRelease target namespace.

The existing provider manifests use the shared `technitium-creds` Secret.
A different Secret name can be supplied for an individual zone if separate
Technitium credentials are preferred.

The referenced Secret must contain three keys:

- `username`: Technitium API username.
- `password`: Technitium API password.
- `txt-encrypt-aes-key`: a stable, randomly generated 32-byte AES-256-GCM key,
  stored as standard Base64.

The RGD enables ExternalDNS TXT encryption on every provider. It injects
`txt-encrypt-aes-key` into the main ExternalDNS container as
`TXT_ENCRYPT_AES_KEY`, then configures `--txt-encrypt-aes-key` using
Kubernetes' container-argument environment expansion. The RGD and HelmRelease
contain only the variable reference, not the secret value.

The key is shared by providers using the same credentials Secret. Keep it
stable and backed up. If providers use different Secrets, each Secret may
have its own key, but that key must remain unchanged for the lifetime of
the corresponding provider's encrypted TXT records.

To add another independent zone:

1. Create your actual authoritative root zone in Technitium.
2. Add `providers/<root-domain>.yaml` using this shape, replacing the
   placeholders with the domain and a DNS-safe instance slug:

   ```yaml
   apiVersion: kro.k8s.birb.it/v1alpha1
   kind: ExternalDNSProvider
   metadata:
     name: external-dns-<domain-slug>
     namespace: flux-system
   spec:
     rootDomain: <your-real-root-domain>
     credentialsSecret: technitium-creds
   ```

3. Add the new filename to `providers/kustomization.yaml`.

The instance metadata name becomes the HelmRelease and Helm release name.
Use a DNS-safe name such as `external-dns-example-org`; the
`rootDomain` value remains the exact domain, including its dots. Each
provider has a unique TXT owner ID because the owner ID is the root domain
itself. Do not configure overlapping root domains in multiple provider
instances.

## Discovery and publication

Every provider watches these sources:

- **Traefik IngressRoutes** (`traefik-proxy`): each route needs an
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

For a new Traefik IngressRoute, add this under `metadata.annotations`:

```yaml
external-dns.kubernetes.io/target: "10.10.10.10"
```

For a LoadBalancer Service, add both a hostname and its intended target:

```yaml
external-dns.kubernetes.io/hostname: service-name.birb.it
external-dns.kubernetes.io/target: "10.10.10.20"
```

For a standard Kubernetes Ingress, ensure its host belongs to the provider's
root domain and that its ingress controller populates
`.status.loadBalancer.ingress`. For the internal Traefik class this is
provided by `providers.kubernetesIngress.publishedService.enabled`.

## Credentials and Technitium setup

1. Create each actual authoritative root zone in Technitium (currently
   `birb.it`, plus any additional domain you control) and make the HTTPS
   API endpoint reachable from the cluster.
2. Create a dedicated Technitium user named `external-dns-webhook` and grant
   it membership in the DNS admin group, as described in the
   [webhook credential guide](https://github.com/djr747/external-dns-technitium-webhook/blob/v2.0.3/docs/CREDENTIALS_SETUP.md).
3. Replace the placeholder `TECHNITIUM_URL` in
   `install/external-dns-rgd.yaml` with the actual HTTPS API URL. For an
   in-cluster Technitium service, use its stable Service DNS name and ensure
   the TLS certificate covers that name.
4. Create `providers/technitium-creds.yaml` with this Secret structure,
   then encrypt it with SOPS and rename it to
   `providers/technitium-creds.sops.yaml`:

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
     # Generate with: openssl rand -base64 32
     txt-encrypt-aes-key: REPLACE_WITH_THE_GENERATED_BASE64_KEY
   ```

   Generate the encryption key separately:

   ```sh
   openssl rand -base64 32
   ```

   Paste the output into `txt-encrypt-aes-key`. This produces 32 random
   bytes encoded as Base64, as required by ExternalDNS. Do not regenerate the
   key when recreating the Secret or changing provider manifests.

   ```sh
   sops --encrypt --in-place kubernetes/external-dns/providers/technitium-creds.yaml
   mv kubernetes/external-dns/providers/technitium-creds.yaml kubernetes/external-dns/providers/technitium-creds.sops.yaml
   ```

   The component-local `.gitignore` excludes this plaintext staging file.
   Add `- technitium-creds.sops.yaml` to
   `providers/kustomization.yaml`. The provider Flux Kustomization already
   enables SOPS decryption with `sops-age`. Commit only the encrypted file.
5. If Technitium uses a private CA, create a ConfigMap containing the CA PEM
   bundle in namespace `external-dns`, add `TECHNITIUM_CA_BUNDLE_FILE` to
   `provider.webhook.env` in the RGD, and mount the ConfigMap using the Helm
   chart's `provider.webhook.extraVolumeMounts` and `extraVolumes` values.

The webhook requires HTTPS (normally port `53443`) and validates the server
certificate. Do not disable TLS verification.

## TXT ownership metadata encryption

The RGD enables ExternalDNS TXT encryption with AES-256-GCM. This protects
the ownership metadata stored in TXT record values, including the owning
Kubernetes resource and namespace. The encryption key is read from the
`txt-encrypt-aes-key` entry in the provider's `credentialsSecret`.

Encryption protects only the TXT **value**. DNS record names, hostnames,
A/AAAA/CNAME targets, the `external-dns-` TXT record prefix, and ordinary
DNS query results remain visible to anyone who can query the zone.

ExternalDNS can still read existing plaintext ownership TXT values after
encryption is enabled, but it does not automatically rewrite every unchanged
record just because the flag was switched on. If an earlier non-encrypted
deployment already wrote TXT values, those values remain plaintext until
their ownership records are rewritten. The ExternalDNS component in this
repository remains staged and dry-run by default, so a first real activation
with the encrypted template will write encrypted TXT values from the start.

**Keep the key stable.** ExternalDNS supports one active TXT encryption key
per instance. Replacing it without migrating existing encrypted TXT values
makes those records unreadable to that instance, so it will treat them as
unowned. Key rotation requires stopping the controllers and migrating all
existing TXT values with the old and new keys before restarting them. Back up
the SOPS-encrypted Secret securely and do not casually regenerate the key.

The chart passes the key to ExternalDNS through a command-line flag populated
from a Secret-backed environment variable. The plaintext value is not stored
in the RGD or HelmRelease values, although it is available to the running
ExternalDNS process and privileged users able to inspect its container.

See the upstream [TXT registry encryption documentation](https://kubernetes-sigs.github.io/external-dns/v0.24.0/docs/registry/txt/)
for implementation details and the manual key-rotation procedure.

## Activation and safe rollout

1. Confirm the authoritative zones, API endpoint, credentials Secret, and
   optional CA bundle are ready.
2. Add `- external-dns/flux.yaml` to `kubernetes/kustomization.yaml`.
   This activates the two-stage Flux rollout: install the RGD and HelmRepo,
   then apply the provider instances.
3. Review the dry-run output from both ExternalDNS releases. The RGD keeps
   `dry-run: true` and `policy: upsert-only` enabled by default.
4. Once the planned records are correct, remove `dry-run: true` from the
   RGD template. Kro will reconcile every existing provider instance from
   the updated graph revision, updating both HelmReleases without editing
   the per-domain provider files.

The policy remains `upsert-only`, which prevents ExternalDNS from deleting
records. Keep it that way unless full synchronization and deletion of
records it owns are explicitly desired.

## Version management

The ExternalDNS chart version and Technitium webhook image tag are pinned in
the RGD template. Their adjacent `# renovate:` annotations are read by the
repository's Renovate regex custom manager, even though the versions are
nested inside an RGD. A version update changes the RGD template; Kro creates
a new graph revision and reconciles each provider instance against it.

The ExternalDNS chart is currently pinned to `1.24.0` (controller
`v0.24.0`). The Technitium webhook image is pinned to `v2.0.3`, which
publishes a `linux/arm64` image for this cluster.
