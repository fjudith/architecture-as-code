# calm-hub Helm chart

Runs [CALM Hub](../../calm-hub) on Kubernetes. Chart version 0.3.0, written for Hub 0.11.0. Works with Helm 3.8+ and Helm 4.

## Scope

The chart deploys Hub, a ConfigMap with `application.properties`, a Service, and optionally an Ingress, a Gateway API HTTPRoute, a NetworkPolicy and a PodDisruptionBudget. It can also run the database, in three modes.

| `mongodb.mode` | What runs the database | Use for |
|----------------|------------------------|---------|
| `external` (default) | Your own MongoDB 5.0 or later. The chart only needs a connection string Secret. | Production with Atlas or a self-managed MongoDB |
| `documentdb-standalone` | One [DocumentDB](https://documentdb.io) pod (Linux Foundation, MongoDB-compatible, on PostgreSQL) from the `documentdb-local` image, started by this chart | Development and test |
| `documentdb-operator` | A `DocumentDB` custom resource reconciled by the [DocumentDB Kubernetes Operator](https://github.com/documentdb/documentdb-kubernetes-operator), which builds on CloudNativePG. `instancesPerNode: 1` is a single instance, `2` or `3` is a cluster with replicas. | Clustered DocumentDB |

Not included:

- Database seeding. Hub expects the released meta-schemas in the database. Upstream seeds them with `calm-hub/mongo/init-mongo.js` on first start of an empty Compose volume. Run that script against your database before the first start.
- The DocumentDB operator, CloudNativePG and cert-manager. Install them first for `documentdb-operator` mode.
- A Gateway. The HTTPRoute attaches to one you own.
- GitHub mode and the read-only images.

## Install

External MongoDB:

```bash
kubectl create secret generic calm-hub-mongodb \
  --from-literal=connection-string='mongodb://USER:PASS@mongo.example:27017/calmSchemas?authSource=admin'

helm install calm-hub ./charts/calm-hub -f my-values.yaml
```

Values files for each variant are in `ci/`:

| File | Variant |
|------|---------|
| `ci/secure-values.yaml` | External MongoDB, OIDC, Ingress, NetworkPolicy, PDB |
| `ci/proxy-auth-values.yaml` | `proxy-auth` behind an authenticating proxy |
| `ci/no-auth-values.yaml` | Throwaway install |
| `ci/documentdb-standalone-values.yaml` | Single DocumentDB pod started by the chart |
| `ci/documentdb-operator-values.yaml` | Clustered DocumentDB through the operator, verified TLS, Gateway API |
| `ci/extensions-values.yaml` | Hub with the `c4` and `ea-layers` extension sidecars |

The chart fails the render when a required value is missing, when `baseUrl` ends with a slash, when `auth.profile=no-auth` is not confirmed with `auth.allowNoAuth=true`, when `auth.oidc.tlsVerification=none`, or when a DocumentDB or Gateway setting is inconsistent.

## DocumentDB

Both DocumentDB modes need a Secret with the keys `username` and `password`, created by you:

```bash
kubectl create secret generic documentdb-credentials \
  --from-literal=username=calmhub \
  --from-literal=password="$(openssl rand -hex 24)"
```

Hub receives the credentials as environment variables and builds the connection string with Kubernetes `$(VAR)` expansion, so the password must contain only URL-safe characters. A hex string does.

The connection string uses the DocumentDB gateway on port 10260 with `directConnection=true` and `tls=true`. In operator mode it adds `authMechanism=SCRAM-SHA-256` and `replicaSet=rs0`, as the operator documents.

**TLS.** The gateway serves a certificate that the operator or the image generates.

- `mongodb.documentdb.tls.mode=insecure` accepts any certificate. You must also set `tls.allowInsecure=true`. This is the only choice for `documentdb-standalone`.
- `mongodb.documentdb.tls.mode=ca` verifies the gateway against `ca.crt` from `tls.caSecret`, through the Quarkus TLS registry. Use it with `operator.tlsGateway.mode: CertManager` or `Provided`.

**Operator mode.** The chart renders one `DocumentDB` resource (`documentdb.io/v1`) with `nodeCount: 1`, the requested `instancesPerNode`, the storage settings and `exposeViaService.serviceType: ClusterIP`. Put anything else in `mongodb.documentdb.operator.extraSpec` (backup, monitoring, resources, replication). The resource carries `helm.sh/resource-policy: keep`, so `helm uninstall` leaves the database. Storage keeps `persistentVolumeReclaimPolicy: Retain` by default.

Install the operator first:

```bash
helm install documentdb-operator oci://ghcr.io/documentdb/documentdb-operator \
  --namespace documentdb-operator --create-namespace --wait
```

It needs cert-manager and Kubernetes 1.32 or later. The operator chart was at 1.2.2 when this chart was written.

**Hub on DocumentDB is not verified.** Upstream tests Hub against MongoDB. DocumentDB implements the MongoDB wire protocol but not every feature, and nobody has run Hub's integration suite against it as far as I found. Run that suite, or at least a seed and a push and read of one architecture, before relying on this.

## Extensions

`extensions.enabled=true` runs the two extensions that the CALM project owns as sidecars of the Hub pod:

| Sidecar | Adds | Port (loopback) |
|---------|------|-----------------|
| `c4` | The C4 lens of the Diagram tab | 8093 |
| `ea-layers` | The Layers lens (business, application, technology) | 8094 |

Each sidecar is a native sidecar: an init container with `restartPolicy: Always`. Hub reads the extension folder only at start-up, and the sidecars copy their manifest and notation into the shared `emptyDir` when they start, so Kubernetes starts them first and waits for their startup probe. This needs Kubernetes 1.29 or later, and the render fails on an older cluster when extensions are enabled. The folder is mounted read-only in Hub.

The sidecars listen on `127.0.0.1` only, so no other pod can reach them, and Hub calls them on loopback, which needs no `allow-http`. The startup probe runs `node` inside the container, because the kubelet cannot reach a loopback port.

Hub signs a short-lived identity assertion for each call, and each sidecar checks it against Hub's public keys at `/api/calm/auth/jwks`. Create the key pair and the Secret first:

```bash
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out hub-private.pem
openssl pkey -in hub-private.pem -pubout -out hub-public.pem
kubectl create secret generic calm-hub-identity \
  --from-file=hub-private.pem --from-file=hub-public.pem
```

```yaml
extensions:
  enabled: true
  identity:
    existingSecret: calm-hub-identity
```

Every replica reads the same Secret, so all Hub pods sign with the same key. To rotate, add the new key pair to the Secret, make it `privateKey` and `publicKey`, and list the old public key in `identity.extraPublicKeys` for at least the assertion lifetime.

The sidecars fetch the JWKS from `extensions.hubUrl`. Under `proxy-auth` and `no-auth` that is `http://127.0.0.1:8080`. Under `secure` Hub's certificate does not name `127.0.0.1`, so the chart uses `baseUrl`. The pod must be able to reach that URL, which usually means going out through the Ingress or Gateway. Set `extensions.hubUrl` if you expose Hub another way.

**Images.** Upstream tags the extension images only as `main` and `sha-<commit>`. The chart pins `sha-96ca47e` by digest, which is the `main` build of 2026-12-21, newer than Hub 0.11.0. A newer extension manifest can ask for something an older Hub rejects. Hub's own `main` image has the same commit, so if the lenses do not show, try the Hub `sha-96ca47e` image first. Pin a Hub and extension pair built from one commit when you can.

## Gateway API

```yaml
gateway:
  enabled: true
  hostnames: [calm-hub.example.com]
  parentRefs:
    - name: shared-gateway
      namespace: gateway-system
      sectionName: https
```

The chart renders an `HTTPRoute` (`gateway.networking.k8s.io/v1`) that sends `/` to Hub. Every path in `gateway.blockedPaths` (default `/mcp`) gets a rule without a backend. The Gateway API answers such a request with HTTP 500, so it never reaches Hub.

Under the `secure` profile Hub serves HTTPS only. Configure `gateway.backendTLS` to render a `BackendTLSPolicy` with the Hub certificate's hostname and a CA ConfigMap, or set `gateway.backendTLS.managedExternally=true` if your Gateway implementation uses another resource. The Service port carries `appProtocol: https` in that profile. Without either setting, the render fails. `gateway.backendTLS.apiVersion` defaults to `gateway.networking.k8s.io/v1`. Older Gateway API releases serve this kind as `v1alpha3`.

## Helm 4

The chart uses `apiVersion: v2`, plain Go templates and no hooks, plugins or post-renderers, so it needs nothing special from Helm 4. Helm 4 applies resources with server-side apply by default. The Deployment sets every field it needs, and the DocumentDB resource is owned by Helm like any other. `helm lint` and `helm template` pass for every file in `ci/` on both Helm 3.18.6 and 4.3.3.

## Defaults that matter

| Setting | Default | Why |
|---------|---------|-----|
| `image.digest` | 0.11.0 index digest | The 0.9.0 tags were re-pushed on 2026-11-25, so a tag alone is not stable. Update the digest with the tag. |
| `replicaCount` | 1, strategy `Recreate` | Startup migrations are one-way and use a lock. |
| `auth.profile` | `secure` | Hub rejects all requests under the default profile. |
| `config.logLevel` | `INFO` | Upstream ships `DEBUG` for `org.finos.calm`. |
| `config.mcpEnabled` | `false` | The `/mcp` endpoint is experimental and exposes write tools. |
| `config.blockMcpPath` | `true` | Adds a deny policy for `/mcp` in Hub. |
| `baseUrl` | required | Hub verifies `$id` values against it and signs tokens with it as issuer. |
| `securityContext` | non-root 185, read-only root filesystem | `/tmp` is an `emptyDir`. |

Configuration reaches Hub in two ways. `QUARKUS_PROFILE` and the database connection are environment variables. Everything else is a ConfigMap loaded through `SMALLRYE_CONFIG_LOCATIONS` with `config_ordinal=500`, so it overrides the properties in the image. Use `config.extra` for more properties and `extraEnv` for more variables.

## Profiles

- `secure`: Hub validates OIDC JWTs and terminates TLS itself on 8443 from `tls.secretName`. The Ingress must speak HTTPS to the backend. The chart adds the `nginx.ingress.kubernetes.io/backend-protocol: HTTPS` annotation when `ingress.className` is `nginx`. Only Keycloak is documented upstream.
- `proxy-auth`: Hub trusts the `Remote-User` header (`auth.proxy.usernameHeader`). Hub must be reachable only through the authenticating proxy. Enable `networkPolicy` and list the proxy in `networkPolicy.ingressFrom`. The proxy must strip any client-supplied `Remote-User`.
- `no-auth`: open access, for throwaway installs.

## Upgrades

Take a database snapshot before every upgrade. Schema migrations (decorator split, schema version 18) have no rollback. Upgrade the image tag and digest together.

## Status

Verified on 2026-12-22:

- `helm lint` and `helm template` pass on Helm 3.18.6 and 4.3.3 for all six files in `ci/`.
- Rendered manifests pass `kubeconform` (Kubernetes 1.32, `HTTPRoute` and `BackendTLSPolicy` against the CRDs catalog).
- The rendered `DocumentDB` resource passes validation against the `v1` schema of the operator CRD (release 1.2.2).
- The validation failures trigger as designed.

Not verified, because no cluster or container runtime was available:

- The Hub pod starts with a read-only root filesystem.
- `SMALLRYE_CONFIG_LOCATIONS` loads the ConfigMap and its values win over the image defaults, including the TLS file paths.
- The `deny` policy on `/mcp` coexists with the `secure` profile's own `/mcp/*` permission.
- `/q/swagger-ui` as probe path under each profile. Hub has no `/q/health` endpoint.
- `QUARKUS_PROFILE` works for the native image.
- Hub's Mongo client connects to the DocumentDB gateway with this connection string, and accepts the CA through `quarkus.mongodb.tls-configuration-name`. The repository pom pins Quarkus 3.40.2 on `main`, which has the TLS registry. The version inside the 0.11.0 image was not checked.
- The `documentdb-local` container runs under the chart's pod settings, and `/usr/local/bin/documentdb-healthcheck` exists in the pinned tag.
- Hub works on DocumentDB at all.
- The Gateway API HTTP 500 for blocked paths on your Gateway implementation.
- The extension sidecars start under the chart's security context (read-only root filesystem, user 185), copy their manifest, and Hub loads it and shows the lenses.
- `/healthz` and `/extension/*` on the pinned extension images, and the exec probe's `fetch` on the Node version they ship.
- Hub 0.11.0 with the `sha-96ca47e` extension images (version skew, see Extensions).
- The sidecar fetching the JWKS over `baseUrl` under the `secure` profile.
- Multi-replica Hub behaviour.
