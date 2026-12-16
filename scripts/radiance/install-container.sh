#!/usr/bin/env bash
# T02: verify Docker access and pull the pinned Radiance image (no tag substitution).
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
rad_log t02-install-container
: "${RAD_IMAGE_REF:?Set RAD_IMAGE_REF to the reviewed pinned image reference, e.g. stilldeadcode/radiance@sha256:...}"
docker info >/dev/null
docker pull "$RAD_IMAGE_REF"
docker image inspect "$RAD_IMAGE_REF" --format 'image_ref={{.RepoTags}} image_id={{.Id}}'
