# Slidge

This installs two independent Slidge XMPP external components:

- Slidgram: Telegram at `telegram.xmpp.birb.it`
- Slidgnal: Signal at `signal.xmpp.birb.it`

The user's actual XMPP JID remains on `birb.it` (for example,
`ingwie@birb.it`). The component domains are separate XEP-0114 gateway
identities underneath `xmpp.birb.it`; they are not user accounts. The
component hostnames should resolve to the existing ejabberd LoadBalancer
address, like the other XMPP service names.

## Architecture

Each gateway runs in its own namespace and connects outbound to
`ejabberd-internal-svc.ejabberd.svc.cluster.local:5347`. The external-component
listener is cluster-internal; it is not exposed by a LoadBalancer or Ingress.
XEP-0114 does not provide transport encryption, so keep this connection on
the trusted cluster network.

The component password originates from an External Secrets Operator
`Password` generator in the `ejabberd` namespace. The resulting Secret is
annotated to allow Reflector to copy it only into its matching bridge
namespace. Each bridge has an explicit Reflector mirror Secret:

- `ejabberd/component-telegram-password` → `slidge-telegram/component-telegram-password`
- `ejabberd/component-signal-password` → `slidge-signal/component-signal-password`

The bridge pods use the mirrored password. No component passwords or
plaintext credentials are stored in Git.

## Persistence and database

Both gateways use Slidge's documented SQLite default for its generic gateway
state, persisted on their individual `local-bunker` PVCs. The upstream
configuration reference exposes a SQLAlchemy `db-url`, but explicitly says
SQLite is highly recommended and other backends such as PostgreSQL are much
less tested. These manifests therefore do not configure PostgreSQL.

Slidgnal additionally keeps Signal protocol state in a separate SQLite
database under `/var/lib/slidge`. Its default journal mode is WAL; this
deployment overrides it to `DELETE` so the database does not use WAL on the
synchronous NFS-backed `local-bunker` volume. The protocol-state database
cannot be moved to Slidge's generic SQLAlchemy database.

The upstream containers run as UID/GID 10000. Each bridge has its own PVC,
mounted for that identity. Both workloads use one replica and a `Recreate`
strategy so no two processes access the same database directory concurrently.

## Account registration

Only `ingwie@birb.it` is permitted to register with either gateway, and that
JID is configured as the gateway administrator. This deliberately overrides
Slidge's inferred JID-domain validator: the component JIDs are in
`xmpp.birb.it`, while the actual user JID is in `birb.it`.

Slidgram does not have Telegram API ID/hash configured globally. During
registration, provide the Telegram API credentials requested by the gateway;
they can be obtained from https://my.telegram.org/apps.

Register each component from an XMPP client that supports service discovery
and ad-hoc commands, or send `register` to the component JID. For example,
register with `telegram.xmpp.birb.it` and `signal.xmpp.birb.it` respectively.

## Flux activation

The component is defined by `kubernetes/slidge/flux.yaml`, but is deliberately
not added to the root `kubernetes/kustomization.yaml`. The ejabberd-side
listener and generated component credentials are part of the already-active
XMPP deployment. The two Slidge workloads will remain uninstalled until the
root Kustomization is explicitly updated with:

```yaml
  - slidge/flux.yaml
```

No HTTP upload handler, public Slidge endpoint, or additional HTTP DNS name
is created by these manifests. Chat attachment upload can be configured later
through ejabberd's HTTP upload module once its domain and endpoint are chosen.
