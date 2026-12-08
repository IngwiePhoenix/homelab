# Copy this Role and RoleBinding into each namespace containing a Secret
# the worker is explicitly allowed to read. Replace all placeholders.
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: ${WORKER_NAME}-secret-reader
  namespace: ${SECRET_NAMESPACE}
rules:
  - apiGroups: [""]
    resources: ["secrets"]
    resourceNames:
      - ${SECRET_NAME}
    verbs: ["get"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: ${WORKER_NAME}-secret-reader
  namespace: ${SECRET_NAMESPACE}
subjects:
  - kind: ServiceAccount
    name: ${WORKER_NAME}
    namespace: conductor-workers
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: ${WORKER_NAME}-secret-reader
