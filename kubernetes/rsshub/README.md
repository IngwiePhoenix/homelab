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

For feed discovery, use [RSSHub Radar](https://github.com/DIYgod/RSSHub-Radar)
in a browser, or [Folo](https://folo.is/) as a reader. Both work with a
self-hosted RSSHub instance; Radar consumes the instance's
`/api/radar/rules` endpoint. OIDC is not configured at the ingress because an
interactive login redirect would prevent unattended RSS readers from fetching
feeds; RSSHub's access key is the compatible protection mechanism.
