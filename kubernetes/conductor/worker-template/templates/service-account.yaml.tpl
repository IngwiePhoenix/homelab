apiVersion: v1
kind: ServiceAccount
metadata:
  name: ${WORKER_NAME}
  namespace: conductor-workers
automountServiceAccountToken: true
