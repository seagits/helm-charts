# sg-keycloak image: Keycloak with its build-time options fixed, so the container runs `start --optimized`.
# Build-time options cannot change at run time, so PostgreSQL, health, metrics and the cache stack are set here.
# Publish is a coordinator step (ECR Public, tag = Keycloak version). Local rig: docker build -t sg-keycloak:rig image/
ARG KC_VERSION=26.8.4
FROM quay.io/keycloak/keycloak:${KC_VERSION} AS builder

ENV KC_DB=postgres \
    KC_HEALTH_ENABLED=true \
    KC_METRICS_ENABLED=true \
    KC_CACHE=ispn \
    KC_CACHE_STACK=kubernetes

RUN /opt/keycloak/bin/kc.sh build

FROM quay.io/keycloak/keycloak:${KC_VERSION}
COPY --from=builder /opt/keycloak/ /opt/keycloak/
USER 1000
ENTRYPOINT ["/opt/keycloak/bin/kc.sh"]
