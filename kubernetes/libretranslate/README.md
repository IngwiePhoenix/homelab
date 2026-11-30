# LibreTranslate

LibreTranslate runs three ARM64 replicas behind one Kubernetes Service. A shared
`local-bunker` volume keeps the Argos Translate and MiniSBD model downloads
available to every replica, and the StatefulSet starts replicas in order so the
first pod completes the initial model bootstrap before the next pod starts.

No `LT_LOAD_ONLY` setting is supplied: LibreTranslate installs all language
models available in the upstream package index. The model PVC is sized at 20 GiB
to leave room for model updates as well as the current model set.

## API key

External Secrets Operator generates a 64-character hexadecimal API key and
stores it in the `libretranslate-api-creds` Secret. The same key is seeded into
each replica's local SQLite database by its init container; the SQLite files
themselves are not shared.

Retrieve the key when the Flux secret Kustomization is Ready:

```sh
kubectl -n libretranslate get secret libretranslate-api-creds \
  -o jsonpath='{.data.password}' | base64 -d
```

The LibreTranslate web UI is protected by VoidAuth. After signing in, use the
key icon in the navigation bar and paste the key retrieved above.

Machine clients can call the API without OIDC or ForwardAuth. Send the key as
the `api_key` field in the JSON or form body, for example:

```sh
curl https://translate.birb.it/translate \
  -H 'Content-Type: application/json' \
  -d '{"q":"Hello world","source":"en","target":"de","api_key":"YOUR_API_KEY"}'
```

The key is configured for 60 requests per minute and a 10,000-character limit
per replica. Requests without a valid key are rejected by LibreTranslate. The
`/languages` endpoint, API documentation, file uploads, and translated-file
downloads remain behind VoidAuth. LibreTranslate's file-download endpoint does
not validate API keys, so file translation is intentionally not exposed on the
ForwardAuth-free machine API route.

## Exposure and activation

The IngressRoute currently uses only `websecure`, matching the cluster's
internal Traefik entrypoint. The `edge` entrypoint can be added later if the
external Traefik instance is enabled and public API exposure is desired.

The component's `flux.yaml` is intentionally not referenced from
`kubernetes/kustomization.yaml`. Add it there only when ready for Flux to
reconcile the generated key and deployment.
