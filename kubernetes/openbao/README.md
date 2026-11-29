# OpenBao

OpenBao is the central secrets service for workloads running outside the
Kubernetes cluster. Kubernetes/ESO integration and Docker-host Agent
configuration are deliberately left for a later change.

- UI and API: https://openbao.birb.it
- Internal Service: `openbao-active.openbao.svc.cluster.local:8200`
- Storage: Integrated Storage (Raft), three members
- Persistent volumes: three 10Gi `local-bunker` PVCs
- Server identity: UID `100`, GID `1000`
- Helm chart: `openbao/openbao` `0.30.0`
- Server image: `quay.io/openbao/openbao:2.7.3`

The chart and server image are pinned independently. The chart supports
Kubernetes 1.30+, and this cluster runs k0s 1.37. The chart's default
standalone mode is intentionally overridden with a three-member Raft cluster.

## Activation

This component is staged and is not referenced from
`kubernetes/kustomization.yaml`. When ready, add:

```yaml
- openbao/flux.yaml
```

No root Kustomization change or live cluster operation is included in this PR.

## TLS

A namespace-local cert-manager CA is created for OpenBao's API and Raft
listeners. The server certificate includes the public hostname, active
Service name and StatefulSet peer DNS names. Traefik terminates the public
connection using the existing wildcard `birb.it` certificate, then verifies
its HTTPS connection to the OpenBao active Service using the private CA.

The private CA key is stored in the `openbao-ca` Kubernetes Secret. Treat
that Secret as a signing key: restrict access and include it in protected
cluster backups. The public CA certificate is mounted into OpenBao pods for
Raft peer discovery and is referenced by Traefik's ServersTransport.

## First-time initialization

The Helm release deploys the StatefulSet and persistent volumes. An init
container checks the ownership of each `/openbao/data` volume and, when needed,
repairs it to UID `100` / GID `1000` before the unprivileged OpenBao server
starts. It has only the `CHOWN` and `DAC_OVERRIDE` capabilities and mounts
only the data volume. The ownership check avoids recursively changing the
volume on subsequent restarts.

The StatefulSet intentionally uses the `OnDelete` update strategy. After this
Helm change is reconciled, recreate the three pods one at a time so the updated
init container runs against each existing claim. Wait for each replacement
pod's init container to complete and the pod to become Ready before deleting
the next one:

```sh
kubectl delete pod -n openbao openbao-1
kubectl wait -n openbao --for=condition=Ready pod/openbao-1 --timeout=5m
kubectl delete pod -n openbao openbao-2
kubectl wait -n openbao --for=condition=Ready pod/openbao-2 --timeout=5m
kubectl delete pod -n openbao openbao-0
kubectl wait -n openbao --for=condition=Ready pod/openbao-0 --timeout=5m
```

OpenBao must still be initialized and unsealed manually. Do not put unseal keys or the root
token in Git, Kubernetes manifests, shell history, or chat.

1. Wait until the three OpenBao pods are running and the certificates are
   Ready.
2. Initialize the first member and securely store the output offline:

   ```sh
   kubectl exec -n openbao openbao-0 -- bao operator init -key-shares=5 -key-threshold=3
   ```

3. The Raft `retry_join` configuration lets the other members discover the
   initialized cluster. Check their status and unseal each member using three
   distinct unseal key shares:

   ```sh
   kubectl exec -it -n openbao openbao-1 -- bao operator unseal
   kubectl exec -it -n openbao openbao-2 -- bao operator unseal
   ```

   Repeat the unseal operation three times per member, entering a different
   key share each time. The first member is unsealed by initialization.
4. Verify the cluster:

   ```sh
   kubectl exec -n openbao openbao-0 -- bao status
   kubectl exec -n openbao openbao-0 -- bao operator raft list-peers
   ```

OpenBao uses Shamir sealing here. Each member must be unsealed after a
restart. Recovery keys and the initial root token must be stored securely.
Do not enable ESO or Docker-host agents until initialization, unseal-key
custody, policies and backup procedures have been reviewed.

## Backups and operations

Use Raft snapshots and store them outside the cluster. For example, with an
appropriately authenticated CLI session:

```sh
bao operator raft snapshot save openbao-raft.snap
```

Protect snapshots as secrets: they contain the encrypted OpenBao data store.
Test restore procedures before relying on them.

Do not scale the StatefulSet manually. Raft membership changes require
OpenBao's `operator raft` procedures. Keep the three PVCs and their data when
upgrading or replacing members.

## Future integration

The intended next steps are:

1. Configure a Vault-compatible ESO PushSecret connection to OpenBao.
2. Establish secret path and policy conventions for Docker hosts.
3. Bootstrap one OpenBao Agent per Docker host with a distinct identity.
4. Render selected secrets to host-local files consumed by Compose projects.

No ESO PushSecret, AppRole, Docker-host Agent, or Arcane secret-variable
integration is configured by this deployment.
