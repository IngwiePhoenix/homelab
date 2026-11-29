# OpenBao

OpenBao is the central secrets service for workloads running outside the
Kubernetes cluster. Kubernetes/ESO integration and Docker-host Agent
configuration are deliberately left for a later change.

- UI and API: https://openbao.birb.it
- Internal Service: \`openbao-active.openbao.svc.cluster.local:8200\`
- Storage: Integrated Storage (Raft), three members
- Persistent volumes: three 10Gi \`local-bunker\` PVCs
- Server identity: UID \`100\`, GID \`1000\`
- Helm chart: \`openbao/openbao\` \`0.30.0\`
- Server image: \`quay.io/openbao/openbao:2.7.3\`

The chart and server image are pinned independently. The chart supports
Kubernetes 1.30+, and this cluster runs k0s 1.37. The chart's default
standalone mode is intentionally overridden with a three-member Raft cluster.

## Activation

This component is staged and is not referenced from
\`kubernetes/kustomization.yaml\`. When ready, add:

\`\`\`yaml
- openbao/flux.yaml
\`\`\`

No root Kustomization change or live cluster operation is included in this PR.

## TLS

A namespace-local cert-manager CA is created for OpenBao's API and Raft
listeners. The server certificate includes the public hostname, active
Service name, StatefulSet peer DNS names, and the loopback IP address.

The loopback IP is required because the Helm chart configures the in-pod CLI
endpoint as \`https://127.0.0.1:8200\`. The CA certificate is mounted into each
pod and \`BAO_CACERT\` is set for the server container, so \`bao\` CLI commands
run inside a pod verify the private certificate without disabling TLS
verification.

Traefik terminates the public connection using the existing wildcard
\`birb.it\` certificate, then verifies its HTTPS connection to the OpenBao
active Service using the private CA.

The private CA key is stored in the \`openbao-ca\` Kubernetes Secret. Treat
that Secret as a signing key: restrict access and include it in protected
cluster backups. The public CA certificate is mounted into OpenBao pods for
Raft peer discovery and is referenced by Traefik's ServersTransport.

## First-time initialization

The Helm release deploys all three StatefulSet members with persistent
volumes. An init container checks the ownership of each \`/openbao/data\`
volume and, when needed, repairs it to UID \`100\` / GID \`1000\` before the
unprivileged OpenBao server starts. It has only the \`CHOWN\` and
\`DAC_OVERRIDE\` capabilities and mounts only the data volume. The ownership
check avoids recursively changing the volume on subsequent restarts.

The StatefulSet intentionally uses the \`OnDelete\` update strategy. After a
Helm change that modifies the pod template is reconciled, recreate the three
pods one at a time so the updated init container runs against each existing
claim. Wait for each replacement pod's init container to complete and the pod
to become Ready before deleting the next one:

\`\`\`sh
kubectl delete pod -n openbao openbao-1
kubectl wait -n openbao --for=condition=Ready pod/openbao-1 --timeout=5m
kubectl delete pod -n openbao openbao-2
kubectl wait -n openbao --for=condition=Ready pod/openbao-2 --timeout=5m
kubectl delete pod -n openbao openbao-0
kubectl wait -n openbao --for=condition=Ready pod/openbao-0 --timeout=5m
\`\`\`

OpenBao uses Shamir sealing. Initialization and unsealing are intentionally
manual: unseal keys and the initial root token must never be stored in Git,
Kubernetes manifests, shell history, or chat.

1. Wait until the certificates are Ready and all three pods are Ready:

   \`\`\`sh
   kubectl wait -n openbao --for=condition=Ready certificate/openbao-server-tls --timeout=5m
   kubectl wait -n openbao --for=condition=Ready pod --all --timeout=10m
   \`\`\`

   The readiness probe deliberately treats sealed and uninitialized servers
   as Ready. This allows the StatefulSet to start all three members before
   the first member is initialized.

2. Check node 0 before initializing:

   \`\`\`sh
   kubectl exec -n openbao openbao-0 -- bao status
   \`\`\`

   Continue only when it reports \`Initialized: false\`. If it is already
   initialized, do not initialize it again; recover its existing unseal keys
   and follow the normal unseal procedure.

3. Initialize **only** node 0 and securely store all five key shares and the
   initial root token offline:

   \`\`\`sh
   kubectl exec -it -n openbao openbao-0 -- bao operator init -key-shares=5 -key-threshold=3
   \`\`\`

   Initialization does not unseal the node. Node 0 remains sealed until the
   next step is completed.

4. Unseal node 0 by running the following command three times and entering a
   different key share from the initialization output each time:

   \`\`\`sh
   kubectl exec -it -n openbao openbao-0 -- bao operator unseal
   \`\`\`

   Wait until \`bao status\` reports \`Initialized: true\` and \`Sealed: false\`
   on node 0. This is the first Raft member and must be unsealed before the
   other members can join.

5. The other two members use the configured \`retry_join\` stanzas to discover
   node 0 and join automatically. Do not initialize them and do not run
   \`operator raft join\` manually. Check that each has joined (it should
   report \`Initialized: true\`) before unsealing it:

   \`\`\`sh
   kubectl exec -n openbao openbao-1 -- bao status
   kubectl exec -n openbao openbao-2 -- bao status
   \`\`\`

6. Unseal each joined member. Run the command three times per member, using
   the same three distinct key shares from node 0's initialization output:

   \`\`\`sh
   kubectl exec -it -n openbao openbao-1 -- bao operator unseal
   kubectl exec -it -n openbao openbao-2 -- bao operator unseal
   \`\`\`

7. Verify the cluster. Authenticate with the initial root token when prompted,
   then list the Raft peers:

   \`\`\`sh
   kubectl exec -it -n openbao openbao-0 -- bao login
   kubectl exec -n openbao openbao-0 -- bao operator raft list-peers
   \`\`\`

Before node 0 is initialized and unsealed, the \`retry_join\` log messages
reporting \`Vault is sealed\` are expected: no member is yet able to answer a
Raft bootstrap challenge. They should resolve after node 0 is initialized and
unsealed. If they persist, check node 0's \`bao status\`, TLS trust, and the
peer pod logs before changing or deleting any storage.

Each member uses Shamir sealing and must be unsealed manually after a restart.
The same threshold of key shares is used to unseal every member. Store the key
shares and initial root token securely, separately from the cluster.

## Backups and operations

Use Raft snapshots and store them outside the cluster. For example, with an
appropriately authenticated CLI session:

\`\`\`sh
bao operator raft snapshot save openbao-raft.snap
\`\`\`

Protect snapshots as secrets: they contain the encrypted OpenBao data store.
Test restore procedures before relying on them.

Do not scale the StatefulSet manually. Raft membership changes require
OpenBao's \`operator raft\` procedures. Keep the three PVCs and their data when
upgrading or replacing members.

The PVC retention policy is intentionally set to \`Retain\`. Removing the
Helm release or StatefulSet therefore does not by itself erase the Raft
volumes. For a deliberate, destructive reset of a cluster whose data is no
longer needed, delete the OpenBao PVCs as well (while the \`openbao\`
namespace still exists):

\`\`\`sh
kubectl delete pvc -n openbao --all
\`\`\`

## Future integration

The intended next steps are:

1. Configure a Vault-compatible ESO PushSecret connection to OpenBao.
2. Establish secret path and policy conventions for Docker hosts.
3. Bootstrap one OpenBao Agent per Docker host with a distinct identity.
4. Render selected secrets to host-local files consumed by Compose projects.

No ESO PushSecret, AppRole, Docker-host Agent, or Arcane secret-variable
integration is configured by this deployment.
