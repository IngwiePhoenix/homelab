# SIMPLE worker templates

These files are examples only and are intentionally not referenced by the
parent `kustomization.yaml`. Copy the relevant template into a real worker
component, replace the `WORKER_NAME`, `OWNER`, `IMAGE_TAG` and namespace
placeholders, then add the resulting manifests to that worker's Kustomization.

A Conductor SIMPLE worker is a long-running process that polls the server for
tasks of its registered task type. It does not need a Kubernetes Service:

- Build a versioned container image with the worker's task handlers.
- Deploy it as a Deployment in `conductor-workers`.
- Set `CONDUCTOR_SERVER_URL` to
  `http://conductor.conductor.svc.cluster.local:8080/api`.
- Register the matching task definition in Conductor before using the task
  type in a workflow.
- Use one ServiceAccount per worker. Only bind Kubernetes permissions when
  that worker needs to call the Kubernetes API.

The Role and RoleBinding example is intended to be copied into the namespace
containing the Secret(s) the worker must read. It restricts access to named
Secrets rather than granting list/watch or namespace-wide Secret access.

Workers connect to the in-cluster ClusterIP service. The public IngressRoute
is protected by VoidAuth ForwardAuth.
