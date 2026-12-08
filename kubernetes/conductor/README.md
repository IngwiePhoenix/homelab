# Conductor

Conductor OSS is installed as a Helm release in the `conductor` namespace.
The UI and API are served by the same service on port 8080. The public
`conductor.birb.it` route uses the existing VoidAuth ForwardAuth middleware;
the chart's ClusterIP service remains available to in-cluster workers.

## Backends

- PostgreSQL is provided by the EasyMile operator for workflow state,
  task queues, and workflow/task indexing and search. Conductor is configured
  to use its native PostgreSQL indexing backend, so no Elasticsearch or
  OpenSearch service needs to be deployed.
- Valkey is provisioned through the repository's Kro `Valkey` resource and
  is used for distributed workflow-execution locks.

PostgreSQL indexing keeps the deployment simple, but a dedicated search
backend may be a better fit if indexing/search volume grows substantially.
The database credentials and Valkey password are generated in Kubernetes.
The Helm release references those Secrets; no credential material is stored
in this component.

## Chart and image versions

The component uses the GlobalArt Inc. community Helm chart, pinned at 0.3.1.
That chart's own `appVersion` is 3.32.5, so the release explicitly overrides
the image to the newer stable `conductoross/conductor:3.34.10` image. The
3.34.10 image publishes a linux/arm64 manifest for this cluster.

The Helm chart does not expose an init-container value. A Flux HelmRelease
post-renderer adds the repository-standard wait4x checks for PostgreSQL and
Valkey rather than maintaining a fork of the chart.

## Workers

The `conductor-workers` namespace is created independently. The
`worker-template/templates` directory contains copyable examples for future
Conductor SIMPLE-task workers; those templates are intentionally not included
in the worker Kustomization until a real worker image and task type exist.

The internal Conductor API URL for workers is:

`http://conductor.conductor.svc.cluster.local:8080/api`

## Activation

The component's Flux Kustomizations are defined here, but
`kubernetes/kustomization.yaml` is intentionally not changed. Add
`conductor/flux.yaml` to that file only after the remaining Conductor/VoidAuth
configuration has been reviewed.
