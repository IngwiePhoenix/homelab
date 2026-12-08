# ExternalDNS

This component is deliberately staged and is **not** referenced from
`kubernetes/kustomization.yaml`. Flux will not install it until that root
resource list is changed after Technitium and its credentials are ready.

## Discovery and publication

- The `traefik-proxy` source watches Traefik `IngressRoute` resources.
  Every route needs an `external-dns.kubernetes.io/target` annotation because
  these CRDs do not publish a load-balancer address in status. Existing internal
  `birb.it` routes, including the internal Traefik dashboard route, use the
  internal Traefik address `10.10.10.10`. Routes managed by the separate
  `kubernetes/external` Traefik instance are intentionally not annotated;
  give them their actual public target once that address is established.
- The `service` source is restricted to `LoadBalancer` Services. Set
  `external-dns.kubernetes.io/hostname` on a service to publish a name for
  its load-balancer address. The existing `filex-protocols-svc` is published
  as `filex-protocols.birb.it` with its explicit target `10.10.10.11`.
- The managed zone and domain filter are both `birb.it`. Change them together
  if the Technitium zone should be different.
- TXT registry ownership is enabled with owner ID `homelab` and an
  `external-dns-` prefix to keep ownership records separate from application
  TXT records.

For a new Traefik route, add this under `metadata.annotations`:

```yaml
external-dns.kubernetes.io/target: "10.10.10.10"
```

For a LoadBalancer Service, add both a hostname and its intended target:

```yaml
external-dns.kubernetes.io/hostname: service-name.birb.it
external-dns.kubernetes.io/target: "10.10.10.20"
```

The controller watches only `service` and `traefik-proxy`, not Kubernetes
Ingress resources. The `traefik-proxy` source requires an explicit target
annotation: a Host rule alone is not enough to determine the address.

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

   The unencrypted filename is already ignored by the repository's
   `.gitignore`. Add `technitium-creds.sops.yaml` to this directory's
   `kustomization.yaml` resources list.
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
