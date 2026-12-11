# XMPP bridges

External messaging networks are connected through independent XEP-0114
components. Each bridge has its own namespace, deployment, persistent state,
and component credential mirror.

- `slidge-telegram`: Slidgram at `telegram.xmpp.birb.it`
- `slidge-signal`: Slidgnal at `signal.xmpp.birb.it`
- `slidge-irc`: reserved for a future IRC bridge; not deployed yet

The component hostnames should resolve to the existing ejabberd LoadBalancer
address, like the other XMPP service names. They are component JIDs, not user
accounts. User accounts continue to use `birb.it`, for example
`ingwie@birb.it`.

Both active bridges connect to
`ejabberd-internal-svc.ejabberd.svc.cluster.local:5347`. The external
component listener is cluster-internal and is not exposed through a
LoadBalancer or Ingress. XEP-0114 does not provide transport encryption, so
keep this traffic on the trusted cluster network.

## Component credentials

External Secrets Operator generates the Telegram and Signal component
passwords in the `ejabberd` namespace. The source Secrets allow Reflector to
copy each credential only to its matching bridge namespace:

- `ejabberd/component-telegram-password` →
  `slidge-telegram/component-telegram-password`
- `ejabberd/component-signal-password` →
  `slidge-signal/component-signal-password`

The credentials are separate; they are not stored in Git.

## Persistence

Each gateway has a separate `local-bunker` PVC mounted at
`/var/lib/slidge`, owned by UID/GID 10000. Both Deployments use one replica
and a `Recreate` strategy so two processes cannot concurrently access the same
state directory.

Slidge's generic database defaults to SQLite. Although it exposes a
SQLAlchemy `db-url`, its current configuration reference explicitly
recommends SQLite and warns that PostgreSQL and other backends are much less
tested. These manifests use the upstream default rather than enabling a
less-tested PostgreSQL backend.

Slidgnal additionally stores Signal protocol state in its own SQLite database.
Its journal mode is set to `DELETE` rather than WAL for the NFS-backed
`local-bunker` volume. This database is distinct from Slidge's generic
gateway-state database.

## Access control

`SLIDGE_ADMINS` identifies gateway administrators. It is not the general
registration allowlist. `SLIDGE_USER_JID_VALIDATOR` is the regular expression
that controls which bare XMPP JIDs may register.

For now, registration is restricted to `ingwie@birb.it`. The component JIDs
are under `xmpp.birb.it`, so an explicit validator is needed instead of
Slidge's inferred default domain. To allow other accounts later, broaden the
validator independently of the administrators list.

## Registration

Register with `telegram.xmpp.birb.it` or `signal.xmpp.birb.it` using an XMPP
client that supports service discovery and ad-hoc commands, or send
`register` to the component JID.

Slidgram does not have Telegram API ID/hash configured globally. Supply the
credentials requested during registration; they can be obtained from
https://my.telegram.org/apps.

## Flux activation

The bridge Kustomizations are part of the existing
`kubernetes/xmpp/flux.yaml`. The repository root
`kubernetes/kustomization.yaml` already includes `xmpp/flux.yaml`, so
merging this change will activate the bridge Kustomizations on the next Flux
reconciliation. Review and complete any desired adjustments before merging.

The root Kustomization itself is not modified by this change.
