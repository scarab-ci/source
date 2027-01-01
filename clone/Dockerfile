# The clone image, ghcr.io/scarab-ci/clone (ADR-0045, ADR-0076 §9): git + git-lfs + the tmpfs
# askpass helper + the pre-snapshot config-scrub guard. Scarab's clone library
# (clone.yaml) pins it by digest. An org that trusts the library's source
# gives its Step a long-lived forge token; this image keeps .git/config
# credential-free and reads the token only from the mounted file.
#
# Non-root and minimal per the ADR-0039 restricted baseline: uid 65532, no
# shell tricks required at runtime, nothing writable but HOME and /workspace.
# Pinned by digest; Dependabot proposes newer ones.
FROM alpine:3.25@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e

# `upgrade`: the base's own packages get the fixes made since it was built.
RUN apk upgrade --no-cache \
    && apk add --no-cache git git-lfs ca-certificates \
    && adduser -D -u 65532 scarab \
    && mkdir -p /workspace /scarab/secrets \
    && chown 65532:65532 /workspace

COPY scarab-askpass scarab-config-scrub scarab-clone.sh /usr/local/bin/
RUN chmod 0755 /usr/local/bin/scarab-askpass \
               /usr/local/bin/scarab-config-scrub \
               /usr/local/bin/scarab-clone.sh

USER 65532
ENV HOME=/home/scarab \
    GIT_ASKPASS=/usr/local/bin/scarab-askpass \
    GIT_TERMINAL_PROMPT=0
WORKDIR /workspace

ENTRYPOINT ["/usr/local/bin/scarab-clone.sh"]
