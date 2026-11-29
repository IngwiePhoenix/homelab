# Docker host Kubernetes API access

This component creates a dedicated ServiceAccount for the Docker host. Its
ClusterRole grants only `get` access to Secrets and ConfigMaps in every
namespace. It cannot list, watch, create, update, patch, or delete resources.

**This is intentionally not enabled in the top-level
`kubernetes/kustomization.yaml`.** Add
`- docker-host-reader/flux.yaml` there only when you are ready for Flux to
install it.

## Credentials

The `docker-host-reader-token` Secret is a manually declared
`kubernetes.io/service-account-token` Secret. The Kubernetes token controller
populates its token and CA data after creation; no credential value is
committed to Git. This follows the existing `homepage/sa-secret.yaml` pattern.

The token is long-lived. Treat the generated kubeconfig as a password: keep it
out of Git, restrict its filesystem permissions, and rotate it if the Docker
host is decommissioned or the file is exposed. To rotate it, recreate the
ServiceAccount token Secret and generate a new kubeconfig.

## Generate a kubeconfig

Run the script from a machine that has an administrator kubeconfig for this
cluster and permission to read the `external-access/docker-host-reader-token`
Secret:

```sh
./kubernetes/docker-host-reader/print-kubeconfig.sh \
  --context <admin-context> \
  --server https://10.1.1.100:6443 \
  > /tmp/docker-host-reader.kubeconfig

chmod 600 /tmp/docker-host-reader.kubeconfig
```

Both options are optional:

- `--context` selects the source kubectl context. By default, the current
  context is used.
- `--server` overrides the API server URL from that context. This is useful
  when the admin kubeconfig points to a loopback address that is not reachable
  from the Docker host. The address must be covered by the API server
  certificate SANs, or the source kubeconfig must provide the appropriate
  `tls-server-name`.

The script copies only the selected cluster's API endpoint and CA trust data,
then adds the dedicated ServiceAccount token. It does not copy the admin
identity from the source kubeconfig. It refuses to generate a kubeconfig when
the source context disables TLS verification.

You can also select the source kubeconfig with the standard `KUBECONFIG`
environment variable. The script writes the kubeconfig to stdout and
diagnostics to stderr.

Transfer the file to the Docker host over a secure channel and store it with
restrictive permissions, for example:

```sh
sudo install -o root -g root -m 0600 /tmp/docker-host-reader.kubeconfig \
  /etc/docker-vals/kubeconfig
```

## Verify the access

On the Docker host, use the generated kubeconfig to confirm the identity and
permissions:

```sh
KUBECONFIG=/etc/docker-vals/kubeconfig kubectl auth whoami

KUBECONFIG=/etc/docker-vals/kubeconfig \
  kubectl auth can-i get secrets --all-namespaces

KUBECONFIG=/etc/docker-vals/kubeconfig \
  kubectl auth can-i get configmaps --all-namespaces

KUBECONFIG=/etc/docker-vals/kubeconfig \
  kubectl auth can-i list secrets --all-namespaces

KUBECONFIG=/etc/docker-vals/kubeconfig \
  kubectl auth can-i get pods --all-namespaces
```

Expected authorization results are `yes`, `yes`, `no`, and `no`.

## Network restriction

Kubernetes RBAC does not bind a ServiceAccount to a source IP. Restrict access
to the API server (TCP 6443) separately with the host/router firewall. Allow
the Docker host's address (for example `10.1.1.4/32`) as well as the k0s
nodes and administration clients that need API access. This network rule
affects all API clients, not just this ServiceAccount.

## Using the kubeconfig with vals

The vals Kubernetes provider can retrieve individual Secret keys and ConfigMap
keys directly. For example:

```text
ref+k8s://v1/Secret/production/postgres-credentials/username?kubeConfigPath=/etc/docker-vals/kubeconfig
ref+k8s://v1/Secret/production/postgres-credentials/password?kubeConfigPath=/etc/docker-vals/kubeconfig
ref+k8s://v1/ConfigMap/production/app-config/database-host?kubeConfigPath=/etc/docker-vals/kubeconfig
```

The provider performs individual reads; it does not need `list` or `watch`
permissions. Retrieved Secret values are sensitive and must not be printed in
logs or exposed through diagnostics.
