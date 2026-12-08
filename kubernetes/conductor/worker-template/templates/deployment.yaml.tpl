apiVersion: apps/v1
kind: Deployment
metadata:
  name: ${WORKER_NAME}-app
  namespace: conductor-workers
  labels:
    app.kubernetes.io/name: ${WORKER_NAME}
spec:
  replicas: 1
  revisionHistoryLimit: 3
  selector:
    matchLabels:
      app.kubernetes.io/name: ${WORKER_NAME}
  template:
    metadata:
      labels:
        app.kubernetes.io/name: ${WORKER_NAME}
    spec:
      serviceAccountName: ${WORKER_NAME}
      containers:
        - name: main
          image: ${OCI_REGISTRY}/${WORKER_NAME}:${IMAGE_TAG}
          imagePullPolicy: IfNotPresent
          env:
            - name: CONDUCTOR_SERVER_URL
              value: http://conductor.conductor.svc.cluster.local:8080/api
          resources:
            requests:
              cpu: 50m
              memory: 64Mi
            limits:
              cpu: 500m
              memory: 256Mi
          securityContext:
            allowPrivilegeEscalation: false
            capabilities:
              drop:
                - ALL
            readOnlyRootFilesystem: true
            runAsNonRoot: true
            seccompProfile:
              type: RuntimeDefault
