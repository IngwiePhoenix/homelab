# Movim

Movim is deployed at [https://chat.birb.it](https://chat.birb.it) as the web
client for the XMPP server at `xmpp.birb.it`.

- Container: `ghcr.io/delonium/movim-container:v0.35.5`
- Architecture: ARM64 supported by the upstream image
- HTTP service: `movim-svc:80`
- Ingress: Traefik `websecure` entrypoint with the default `*.birb.it`
  certificate
- Database: shared PostgreSQL, database `movim`
- User assets: `movim-images-pvc` and `movim-emojis-pvc` on `local-bunker`

The container is the Movim project's advised community-maintained image. It
bundles nginx, PHP-FPM, the Movim daemon, and the Galene binary. Production
mode serves HTTP on port 80; Traefik terminates HTTPS. Do not set
`TESTING_MODE`, which would switch the container to its self-signed HTTPS
testing configuration.

## Database

Movim requires its own SQL database. This deployment uses the shared EasyMile
PostgreSQL instance and creates the `movim-db` database and
`movim-db-creds` Secret. The container runs Movim's database migrations
during startup. No SQLite database is used.

## Storage

Movim writes caches, logs, public cache files, uploaded images, and custom
emoji packs. The uploaded images and custom emoji directories are persisted
on `local-bunker`, provisioned with UID/GID 33 (the container's
`www-data` user). `CHOWN_DATA=0` avoids a recursive ownership walk over the
NAS filesystem during each restart.

Transient cache and log directories, including the picture-proxy cache, use
disk-backed `emptyDir` volumes with `medium: ""`. Kubernetes therefore
stores them on the node's default filesystem (the node-local NVMe in this
cluster), not in a memory-backed tmpfs. This avoids both RAM consumption for
rebuildable caches and high-churn writes on the synchronous NFS-backed HDD
array. Cache contents can be rebuilt after a pod replacement. The deployment
is single-replica and uses the `Recreate` strategy.

The container starts under the s6 init system as root and drops its application
services to `www-data` (UID/GID 33). Do not set `runAsNonRoot` or a pod
`runAsUser` override without replacing the upstream entrypoint's privilege
drop and directory setup behavior.

## XMPP connection

Movim is a web client, not an XMPP server. Its daemon makes the XMPP TCP
connection from inside the Pod network. Log in using an account on the
ejabberd domain, for example `admin@xmpp.birb.it`.

The pod must resolve `xmpp.birb.it` to the LAN LoadBalancer address
`10.10.10.15`. The usual client service-discovery record should also exist:

```dns
_xmpp-client._tcp.xmpp.birb.it.  SRV  0 5 5222 xmpp.birb.it.
```

The existing ejabberd configuration exposes `5222/TCP`; no TURN/STUN or UDP
service is required for basic messaging. Voice/video features are not part of
this initial deployment.

## First use

1. Ensure the ejabberd account you intend to use has been registered. One
   example (replace the username and password):

   ```sh
   kubectl exec -n ejabberd deploy/ejabberd-app -- \
     ejabberdctl register admin xmpp.birb.it 'REPLACE_WITH_A_LONG_PASSWORD'
   ```

2. Open `https://chat.birb.it` and sign in with the full JID
   `admin@xmpp.birb.it` and its XMPP password.

3. After the first login has registered the account in Movim, grant that
   account Movim instance administrator rights:

   ```sh
   kubectl exec -n movim deploy/movim-app -- \
     s6-setuidgid www-data php /var/www/movim/daemon.php setAdmin admin@xmpp.birb.it
   ```

The Movim administrator is managed separately from the ejabberd administrator
ACL. The XMPP account remains the identity used to authenticate.

## Network exposure

The IngressRoute uses `websecure`, which is the home/LAN Traefik entrypoint
in this cluster. It does not expose Movim through the public `edge`
entrypoint. The hostname is published to the internal Traefik address by the
repository's ExternalDNS configuration.

If the service should later become public, review the security and
availability implications before switching the route to `edge`.
