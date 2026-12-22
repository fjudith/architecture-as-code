# calm-hub Helm chart

Runs [CALM Hub](../../calm-hub) on Kubernetes. Chart version 0.1.0, tested against Hub 0.9.0 (render and lint only, see Status).

## Scope

The chart deploys Hub, a ConfigMap with `application.properties`, a Service, and optionally an Ingress, NetworkPolicy and PodDisruptionBudget.

Not included:

- MongoDB. Hub needs MongoDB 5.0 or later in writable mode. Supply it yourself and give the chart a Secret with the connection string.
- Database seeding. Hub expects the released meta-schemas in the database. Upstream seeds them with `calm-hub/mongo/init-mongo.js` on first start of an empty Compose volume. Run that script against your database before the first start.
- Extension sidecars (`c4`, `ea-layers`). They need a shared volume and the same signing keys on every replica. Without them the C4 and Layers lenses of the Diagram tab are unavailable.
- GitHub mode and the read-only images. Only the MongoDB mode is supported by this chart version.

## Install

```bash
kubectl create secret generic calm-hub-mongodb \
  --from-literal=connection-string='mongodb://USER:PASS@mongo.example:27017/calmSchemas?authSource=admin'

helm install calm-hub ./charts/calm-hub -f my-values.yaml
```

A minimal `my-values.yaml` for the `secure` profile (see `ci/secure-values.yaml`):

```yaml
baseUrl: https://calm-hub.example.com
mongodb:
  existingSecret: calm-hub-mongodb
auth:
  profile: secure
  oidc:
    authServerUrl: https://keycloak.example.com/realms/calm-hub-realm
tls:
  secretName: calm-hub-tls   # kubernetes.io/tls, for example from cert-manager
ingress:
  enabled: true
  className: nginx
  host: calm-hub.example.com
```

The chart fails the render when a required value is missing, when `baseUrl` ends with a slash, when `auth.profile=no-auth` is not confirmed with `auth.allowNoAuth=true`, or when `auth.oidc.tlsVerification=none`.

## Defaults that matter

| Setting | Default | Why |
|---------|---------|-----|
| `image.digest` | 0.9.0 index digest | The 0.9.0 tags were re-pushed on 2026-11-25. Update the digest with the tag. |
| `replicaCount` | 1, strategy `Recreate` | Startup migrations are one-way and use a lock. |
| `auth.profile` | `secure` | Hub rejects all requests under the default profile. |
| `config.logLevel` | `INFO` | Upstream ships `DEBUG` for `org.finos.calm`. |
| `config.mcpEnabled` | `false` | The `/mcp` endpoint is experimental and exposes write tools. |
| `config.blockMcpPath` | `true` | Adds a deny policy for `/mcp`. |
| `baseUrl` | required | Hub verifies `$id` values against it and signs tokens with it as issuer. |
| `securityContext` | non-root 185, read-only root filesystem | `/tmp` is an `emptyDir`. |

Configuration reaches Hub in two ways. `QUARKUS_PROFILE` and the MongoDB connection string are environment variables. Everything else is a ConfigMap loaded through `SMALLRYE_CONFIG_LOCATIONS` with `config_ordinal=500`, so it overrides the properties in the image. Use `config.extra` for more properties and `extraEnv` for more variables.

## Profiles

- `secure`: Hub validates OIDC JWTs and terminates TLS itself on 8443 from `tls.secretName`. The ingress must speak HTTPS to the backend. The chart adds the `nginx.ingress.kubernetes.io/backend-protocol: HTTPS` annotation when `ingress.className` is `nginx`. Only Keycloak is documented upstream. Other IdPs are untested.
- `proxy-auth`: Hub trusts the `Remote-User` header (`auth.proxy.usernameHeader`). Hub must be reachable only through the authenticating proxy. Enable `networkPolicy` and list the proxy in `networkPolicy.ingressFrom`. The proxy must strip any client-supplied `Remote-User`.
- `no-auth`: open access, for throwaway installs.

## Upgrades

Take a MongoDB snapshot before every upgrade. Schema migrations (decorator split, schema version 18) have no rollback. Upgrade the image tag and digest together.

## Status

Verified: `helm lint` and `helm template` pass for the three files in `ci/`, and the validation failures trigger. Helm 3.18.6.

Not verified, because no cluster or container runtime was available when the chart was written:

- The pod starts with a read-only root filesystem.
- `SMALLRYE_CONFIG_LOCATIONS` loads the ConfigMap and its values win over the image defaults, including the TLS file paths.
- The `deny` policy on `/mcp` takes effect next to the `secure` profile's own `/mcp/*` permission.
- `/q/swagger-ui` as probe path under each profile. Hub has no `/q/health` endpoint.
- Quarkus accepting `quarkus.profile` from `QUARKUS_PROFILE` for the native image. Native images do not read `JAVA_OPTS`, which is why the chart avoids it.
- Multi-replica behaviour.
