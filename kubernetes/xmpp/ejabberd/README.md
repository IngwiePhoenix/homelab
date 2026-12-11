# ejabberd

This installs the first XMPP server component for the planned Movim and
Slidge deployment.

- Primary XMPP account domain: `birb.it`
- XMPP server hostname: `xmpp.birb.it`
- Spaces PubSub service: `spaces.xmpp.birb.it`
- Comments PubSub service: `comments.xmpp.birb.it`
- MUC service: `conference.xmpp.birb.it`
- LAN LoadBalancer: `10.10.10.15:5222/TCP`
- WebSocket/BOSH and Web Admin: internal-only `ejabberd-internal-svc:5280`
- Native PROXY-protocol listener: internal-only `ejabberd-internal-svc:5223`

The Service requests its address from the existing Calico LoadBalancer pool.
Only the direct XMPP client port is exposed through that Service. Federation,
TURN/STUN, and UDP listeners are intentionally not enabled for this LAN-only
first stage.

## Persistence and database

ejabberd uses the shared PostgreSQL instance for SQL-backed data, including
authentication, message archives, MUC persistence, and PubSub. MAM archiving
defaults to `always`, so server-side message history is available across
clients unless a user changes their archive preferences. The SQL schema is
created/updated by ejabberd at startup. The database and role are created
with the repository's EasyMile PostgreSQL CRDs.

The Mnesia spool directory is mounted on `ejabberd-pvc` using `local-bunker`.
This remains necessary for ejabberd's internal state, but chat archives and
other SQL-backed data are kept in PostgreSQL rather than a SQLite file on the
NFS volume. The Deployment is deliberately single-replica with a `Recreate`
strategy. The pod runs as the upstream image's UID/GID 9000, and the PVC's
local-path-provisioner annotations prepare the directory for that identity.

`local-bunker` is backed by the NAS NFS export. NFS is synchronous and hard
mounted in this cluster, but it is still network-backed HDD storage: expect
slower Mnesia I/O than local SSD and keep this deployment to one replica.
Back up both the Mnesia PVC and the PostgreSQL database. Do not mount a SQLite
database on this StorageClass.

The Erlang node name is pinned to `ejabberd@localhost` so Mnesia does not see
a different node identity every time a Deployment pod is replaced.

## TLS and first login

Cert-Manager issues `xmpp-tls` for the XMPP and service domains using the
cluster's existing `letsencrypt-cloudflare` ClusterIssuer. The pod waits for
both the PostgreSQL endpoint and certificate files before starting.

After the Deployment is ready, create the initial administrator account. Use
a unique password and do not put it in Git:

```sh
kubectl exec -n ejabberd deploy/ejabberd-app -- \
  ejabberdctl register ingwie birb.it 'REPLACE_WITH_A_LONG_PASSWORD'
```

The configured administrator JID is `ingwie@birb.it`. The Web Admin handler is
available on the cluster-internal HTTP listener at
`http://ejabberd-internal-svc.ejabberd.svc.cluster.local:5280/admin`.
It is intentionally not exposed through an IngressRoute or LoadBalancer yet.

## Movim Spaces

The configuration enables the PubSub `flat` and `pep` plugins on
`spaces.xmpp.birb.it`, backed by SQL, and the MUC service on
`conference.xmpp.birb.it`, also backed by SQL. ejabberd supports the PubSub
`authorize` access model used by Movim's private-Space workflow. No global
default access model is forced: individual Space nodes should select the
access model required by their privacy settings.

PubSub uses the Movim-recommended configuration: local accounts may create
nodes, PEP notifications are not discarded for offline publishers, and the
per-node item limit is raised to 1000. A separate `comments.xmpp.birb.it`
PubSub service is included for Movim's article-comment nodes.

The XMPP domain and each PubSub/MUC service domain must resolve to
`10.10.10.15` in the LAN DNS resolver:

- `xmpp.birb.it`
- `spaces.xmpp.birb.it`
- `comments.xmpp.birb.it`
- `conference.xmpp.birb.it`

The service domains are virtual hosts handled by ejabberd; they do not need
separate Kubernetes Services or LoadBalancer addresses. No DNS records for
these names are created automatically by this component. The certificate
contains all four names so TLS hostname verification also works when clients
connect to the service domains directly.

The HTTP listener includes BOSH and WebSocket handlers for a future Movim
deployment. It is ClusterIP-only for now; add the appropriate Traefik
IngressRoute and browser-facing HTTPS hostname when Movim is deployed.

## Slidge components

Slidge gateways connect to ejabberd using XEP-0114 external components. The
Telegram and Signal components use `telegram.xmpp.birb.it` and
`signal.xmpp.birb.it`, respectively, and each has an independent credential.
The gateway containers connect over cluster networking to
`ejabberd-internal-svc.ejabberd.svc.cluster.local:5347`.

Slidge derives its service-discovery domain by removing the first label from
the component JID. For example, `telegram.xmpp.birb.it` yields
`xmpp.birb.it`. That hostname is also configured as a minimal local ejabberd
virtual host with `mod_disco` only, so discovery requests are handled inside
ejabberd rather than sent over public DNS/S2S. The actual user/account domain
remains `birb.it`.

No XEP-0363 HTTP upload service is configured for the bridges yet. They use
original legacy attachment URLs where supported; clients may connect directly
to the legacy network to fetch those files, and some encrypted attachments
may not work.

## PROXY protocol

The server has a separate listener on TCP `5223` with
`use_proxy_protocol: true`. ProcessOne documents this option together with
HAProxy's `send-proxy-v2`; the listener therefore expects a PROXY header
before XMPP traffic. It is not exposed on the client LoadBalancer Service.
Only a trusted L4 proxy should ever be allowed to connect to this listener:
ejabberd currently parses the supplied source address before ordinary
connection access rules can restrict who sent the header. Keep this port
internal until the future proxy path and source restrictions are in place.

## GitOps activation

This PR adds the ejabberd Flux Kustomization document at
`kubernetes/xmpp/flux.yaml`, but intentionally does **not** add it to
`kubernetes/kustomization.yaml`. After reviewing the DNS and storage
prerequisites, add `- xmpp/flux.yaml` to the central resources list when you
are ready for Flux to deploy it.

No plaintext secrets or SOPS placeholders are included. PostgreSQL credentials
are generated by the EasyMile CRD, and the TLS secret is managed by
Cert-Manager.
