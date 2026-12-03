# RSSHub

## Access control

RSSHub's `ACCESS_KEY` protects every route and API endpoint except the public
landing page and static assets. This deployment generates a 64-character
alphanumeric key using External Secrets Operator. The generated Secret is
immutable and orphaned from the ExternalSecret so that pruning this Flux
component does not discard the credential. No key material is committed to
Git.

RSSHub accepts the key as a `key` query parameter. For feed subscriptions,
prefer a route-specific `code` instead: it is the MD5 digest of the request
path concatenated with the access key. This avoids distributing the shared
master key to each reader, but anyone holding a code can use that route path.
Codes are path-scoped, not user accounts or independently revocable tokens.
RSSHub does not currently provide per-user token management, OIDC, or
Authorization/Bearer-header authentication.

Retrieve the key from the cluster when configuring a client that needs broad
access:

```sh
kubectl -n rsshub get secret rsshub-access-key \
  -o jsonpath='{.data.password}' | base64 -d
```

Generate a code for a particular feed path with:

```sh
ACCESS_KEY="$(kubectl -n rsshub get secret rsshub-access-key -o jsonpath='{.data.password}' | base64 -d)"
FEED_PATH='/youtube/channel/CHANNEL_ID'
CODE="$(printf '%s' "${FEED_PATH}${ACCESS_KEY}" | md5sum | cut -d' ' -f1)"
printf 'https://rsshub.birb.it%s?code=%s\n' "${FEED_PATH}" "${CODE}"
unset ACCESS_KEY
```

The `/healthz` endpoint is protected as well, so the Kubernetes probes pass
the key using Node's built-in `fetch`. The public homepage has debug statistics
disabled, and crawler indexing is disallowed.

## Discovery and API UI

The browser homepage is intentionally a small status/landing page; RSSHub does
not provide a built-in interactive route finder or end-user accounts. The
interactive Scalar API reference is available at
`/api/reference?key=…` (or with a code for `/api/reference`).

### RSSHub Radar

Set up the [RSSHub Radar](https://github.com/DIYgod/RSSHub-Radar) browser
extension under **Options → General**:

- RSSHub instance: `https://rsshub.birb.it`
- Access key: retrieve it from the Kubernetes Secret using the command above
- Access key format: **code={md5}** (the default; do not select the raw `key` format)

Then use **Update now** to retrieve the protected Radar rules. Radar signs the
rules request for `/api/radar/rules` and also adds a route-specific `code` to
RSSHub feed URLs it discovers. Keep the master key in Radar's extension
settings; don't paste it into individual feed URLs.

Enable **WyrmRSS** under **Quick subscriptions** and set its instance URL to
`https://news.birb.it`.

### WyrmRSS

The WyrmRSS integration uses the instance's built-in subscription page. Its
RSSHub instance must be configured by an admin under **Settings → Integrations
→ RSSHub** as `https://rsshub.birb.it` (base URL only, without a query string
or access key).

When you use Radar's WyrmRSS quick-subscription button, Radar opens
`https://news.birb.it/subscribe?url=…&title=…`. WyrmRSS pre-fills the Add Feed
form; after you sign in (using WyrmRSS's own OIDC login, if enabled) and click
**Add**, it stores an `rsshub://…?code=…` subscription. WyrmRSS preserves the
route-specific code when it resolves that subscription against the configured
RSSHub instance and polls it server-side. No RSSHub master key or separate
WyrmRSS API credential is needed.

This integration requires WyrmRSS v0.36.0 or later; the homelab deployment
currently uses v0.41.0. WyrmRSS's OIDC login authenticates WyrmRSS users only;
it does not authenticate requests to RSSHub.

### Other RSS readers

For any other reader, subscribe to the complete feed URL that includes its
route-specific `?code=…` parameter. Radar's copy button copies this signed
URL. Avoid the raw `?key=…` form, which exposes the shared master key to the
reader and anyone who can inspect its subscription URL.

For manual setup, generate the route code with the shell example above and add
it to the feed URL. Route codes are derived from the route path, so changing
query parameters does not create a separately revocable credential. Rotating
the master key invalidates all previously generated route codes and requires
re-saving affected subscriptions.

RSSHub does not currently provide per-user token management or OIDC itself.
Its access key and route codes are the authentication mechanism compatible
with unattended feed polling.

For additional feed discovery, use [Folo](https://folo.is/) as a reader.
