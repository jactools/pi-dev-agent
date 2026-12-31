#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

BUILD_BASE_IMAGE="${BUILD_BASE_IMAGE:-}"
JAVA_SOURCE_IMAGE="${JAVA_SOURCE_IMAGE:-}"
BUILDKIT_SYNTAX="${BUILDKIT_SYNTAX:-}"
MOODY_NODE_VERSION="${MOODY_NODE_VERSION:-}"
MOODY_JAVA_VERSION="${MOODY_JAVA_VERSION:-}"
SSL_CERT_PATH="${SSL_CERT_PATH:-/etc/ssl/certs/ca-certificates.crt}"

ENV_MODE=""
ENV_NAME=""

usage() {
  cat <<'USAGE'
Usage: scripts/build_dev_images.sh [--local|--corporate] --env dev|test|prod
                                          [--all | --image NAME] [--target CLASS]
                                          [--source CLASS]

REQUIRED (exactly one): --local or --corporate
REQUIRED:               --env dev, --env test, or --env prod

  --local                  Local development (public source defaults)
  --corporate              Corporate deployment with proxy (explicit registry references)
  --env NAME               Environment name; loads .env.<NAME>.<MODE> from the repository root
  --all                    Build every image this repository declares. This is also
                           what happens when neither --all nor --image is given.
  --image NAME             Build only the named image (repeatable). Declared names:
                           base, agent.
  --target CLASS           Build-output registry CLASS: PRIVATE|CORPORATE|PUBLIC.
                           An explicit --target overrides PI_DEV_REGISTRY_TARGET from
                           the env file; the env file keeps its value otherwise.
  --source CLASS           Dependency-source CLASS: PRIVATE|CORPORATE|PUBLIC. See
                           below for what it covers here and which classes are refused.
  -h, --help               Show this help

All CLASS values are CASE-INSENSITIVE: --target private and --target PRIVATE are the
same selection. The vocabulary, the case folding and the refusal of the retired
--registry spelling are canonical's, taken from canonical/lib/args.sh -- not
restated here. --env is NOT case-folded: it names an env file.

--push and --no-push are NOT accepted by this repository. This script builds and
tags locally and publishes nothing, so there is no push path for either to
control; both are refused with that reason rather than accepted and ignored.

The registry ENDPOINT is not this repository's knowledge. Which registry a CLASS
means is declared once, in canonical's contracts/registries.json, and the prefix
is DERIVED through canonical's own helper (canonical/lib/registry_class.sh). No
env file may restate a host, a folder or a fused reference, and there is no
repo-local fallback: a missing submodule, an unknown class and an unconfigured
class all fail the run with canonical's own message.

--source covers the npm channel ONLY. This script configures npm: it mounts
proxy/npmrc (or NPM_CONFIG_FILE) as the `npmrc` build secret, or mounts nothing
and lets the agent build resolve from the public registry. pip is a second
channel this script never touches -- the base Dockerfile accepts PIP_INDEX_URL
and friends as ARGs and this script does not pass them -- so --source says
nothing about pip. Canonical declares no package-index class, so no endpoint is
derived for it either; the class selects between branches this script has.

  --source PRIVATE         The agent install must go through the configured index.
                           Refused when proxy/npmrc and NPM_CONFIG_FILE are both
                           absent (unless only the base image is selected).
  --source PUBLIC          The agent build installs WITHOUT the npmrc secret.
                           Refused when an npmrc IS configured, because a public
                           dependency source contradicts it.
  --source CORPORATE       Refused. canonical/contracts/registries.json declares
                           CORPORATE with a null host, so no endpoint can be derived
                           for it -- the same fail-closed rule --target CORPORATE hits.

Optional environment variable (in .env.<NAME>):
  PI_DEV_REGISTRY_TARGET   Target registry CLASS (default: PRIVATE); an explicit
                           --target on the command line wins over it.

Required Environment Variables (in .env.<NAME>):
  BUILD_BASE_IMAGE         Locally built/loaded moody-ai image (default in local
                           mode: moody-ai-base:latest); required before base build
  JAVA_SOURCE_IMAGE        Java source image (required in corporate mode;
                           local default: eclipse-temurin:25-jdk)
  BUILDKIT_SYNTAX          BuildKit Dockerfile frontend (required in corporate
                           mode; local default: docker/dockerfile:1.7)
  MOODY_NODE_VERSION       Node.js version from moody-ai (local default: 22)
  MOODY_JAVA_VERSION       Java version from moody-ai (local default: 25)
  NPM_CONFIG_FILE          Fallback npmrc path for agent build installs;
                           proxy/npmrc is preferred when present

Examples:
  ./scripts/build_dev_images.sh --local --env dev
  ./scripts/build_dev_images.sh --local --env dev --all --target private
  ./scripts/build_dev_images.sh --local --env dev --image base --source private
  ./scripts/build_dev_images.sh --corporate --env prod
USAGE
}

MODE_FOUND=false

# ---------------------------------------------------------------------------
# Contract CLI switches beyond the profile/environment pair.
#
# The class values are declared HERE, in the parser that owns the switch, so
# nothing downstream has to remember they exist. TARGET is the build-output
# registry class; SOURCE is the class this repository's DEPENDENCIES resolve
# from. They are separate axes and are never conflated.
#
# ALL / IMAGE_FILTERS select which of the declared images this run builds.
# An EMPTY filter list means "everything declared" — the default canonical's
# own selection rule applies when no --image is given.
# ---------------------------------------------------------------------------
PI_DEV_TARGET_CLASS=""
PI_DEV_SOURCE_CLASS=""
PI_DEV_ALL=false
declare -a PI_DEV_IMAGE_FILTERS=()

# The images this repository declares, in build order. --image is validated
# against this list, so a typo names the accepted values instead of building
# nothing and exiting 0.
PI_DEV_BUILD_TARGETS=(base agent)

# canonical's args library is the ONE parser of the contract switch vocabulary
# (canonical/contracts/REPO_CONTRACT.md). This script previously parsed none of
# the class flags. Sourcing canonical means the vocabulary, the case
# normalisation and the retired-name refusals are canonical's decision, not
# this repository's — the same dependency scripts/build_dev_images.sh already
# takes for the registry prefix through canonical/lib/registry_class.sh.
PI_DEV_CC_ARGS="$REPO_ROOT/canonical/lib/args.sh"
if [ ! -f "$PI_DEV_CC_ARGS" ]; then
  echo "ERROR: canonical args library missing: $PI_DEV_CC_ARGS" >&2
  echo "       The contract CLI vocabulary is canonical's; there is no repo-local parser." >&2
  echo "       Run 'git submodule update --init canonical' and retry." >&2
  exit 1
fi
# shellcheck source=/dev/null
source "$PI_DEV_CC_ARGS"

# A library that SOURCES but does not PROVIDE the contract parser is a stale
# submodule, and "command not found" at the first --target is a poor way to
# learn that. Checked here, at the point the dependency is taken, so the
# message names the file, the missing symbol and the remedy. This is a guard on
# the dependency, not a fallback: there is no repo-local parser to fall back to.
if ! declare -F cc_args_class_validate >/dev/null 2>&1; then
  echo "ERROR: $PI_DEV_CC_ARGS does not provide cc_args_class_validate." >&2
  echo "       The contract CLI parser is canonical's and this checkout's canonical/" >&2
  echo "       submodule predates it. Bump the submodule to a canonical release that" >&2
  echo "       carries --source and the case-insensitive class values." >&2
  exit 1
fi

# True if the named build target is in scope. The rule is canonical's
# (cc_args_is_selected): every declared ref when no --image was given, the
# named refs otherwise. Selection is not re-implemented here.
pi_dev_selected() {
  cc_args_is_selected "$1"
}

# Refuse an --image value this repository does not declare.
pi_dev_validate_image() {
  local img="$1" known
  for known in ${PI_DEV_BUILD_TARGETS[@]+"${PI_DEV_BUILD_TARGETS[@]}"}; do
    if [[ "$img" == "$known" ]]; then return 0; fi
  done
  echo "ERROR: Unknown --image value: '$img'" >&2
  echo "       This repository declares: ${PI_DEV_BUILD_TARGETS[*]}" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --local) [ "$MODE_FOUND" = true ] && { echo "ERROR: Can only specify one mode" >&2; exit 1; }; ENV_MODE="local"; MODE_FOUND=true; shift ;;
    --corporate) [ "$MODE_FOUND" = true ] && { echo "ERROR: Can only specify one mode" >&2; exit 1; }; ENV_MODE="corporate"; MODE_FOUND=true; shift ;;
    --env)
      if [[ -z "${2:-}" || "${2#-}" != "$2" ]]; then
        echo "ERROR: --env requires a value (dev, test, or prod)" >&2
        exit 1
      fi
      case "$2" in
        dev|test|prod) ENV_NAME="$2" ;;
        *) echo "ERROR: --env must be one of: dev, test, prod (got '$2')" >&2; exit 1 ;;
      esac
      shift 2
      ;;
    --all)
      if [ "$PI_DEV_ALL" = true ]; then
        echo "ERROR: --all may only be given once" >&2
        exit 1
      fi
      PI_DEV_ALL=true; shift ;;
    --image)
      if [[ -z "${2:-}" || "${2#-}" != "$2" ]]; then
        echo "ERROR: --image requires a value (${PI_DEV_BUILD_TARGETS[*]})" >&2
        exit 1
      fi
      pi_dev_validate_image "$2"
      PI_DEV_IMAGE_FILTERS+=("$2"); shift 2 ;;
    --target)
      if [[ -z "${2:-}" || "${2#-}" != "$2" ]]; then
        echo "ERROR: --target requires a value (PRIVATE|CORPORATE|PUBLIC)" >&2
        exit 1
      fi
      # canonical owns the vocabulary and the case folding: --target private and
      # --target PRIVATE are the same selection, and anything else is refused by
      # canonical's own message naming the switch and the offending value.
      PI_DEV_TARGET_CLASS="$(cc_args_class_validate '--target' "$2")" || exit 1
      shift 2 ;;
    --source)
      if [[ -z "${2:-}" || "${2#-}" != "$2" ]]; then
        echo "ERROR: --source requires a value (PRIVATE|CORPORATE|PUBLIC)" >&2
        exit 1
      fi
      PI_DEV_SOURCE_CLASS="$(cc_args_class_validate '--source' "$2")" || exit 1
      shift 2 ;;
    --push|--no-push)
      # REFUSED, not accepted-and-ignored. This repository has NO registry push
      # path: neither image is published by this script, so there is nothing for
      # --push to turn on and nothing for --no-push to turn off. Accepting either
      # would advertise a capability the script does not have, which is the
      # dead-switch defect. The message names the reason and the real remedy.
      echo "ERROR: $1 is not supported by this repository." >&2
      echo "       scripts/build_dev_images.sh builds and tags locally; it does not" >&2
      echo "       publish to a registry, under any profile. There is no push path" >&2
      echo "       for --push to enable and no push for --no-push to suppress." >&2
      echo "       Omit the flag: the images are tagged with the registry prefix but" >&2
      echo "       stay in the local Docker daemon." >&2
      exit 1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
  esac
done

if [ "$MODE_FOUND" = false ]; then
  echo "ERROR: Must specify --local or --corporate (no defaults allowed)" >&2
  exit 1
fi

if [[ -z "$ENV_NAME" ]]; then
  echo "ERROR: Must specify --env dev, --env test, or --env prod (no defaults allowed)" >&2
  exit 1
fi

# ---------------------------------------------------------------------------
# Selector rule: --all and --image are mutually exclusive.
#
# --all selects every declared image; --image selects the named ones. Asking for
# both is a contradiction and is refused. Supplying NEITHER is not an error:
# canonical's own selection rule (cc_args_is_selected) treats an empty --image
# list as "everything", so the no-selector form means the same set and stays
# accepted — every documented invocation of this script uses it, and making the
# selector mandatory would break invocations nobody retired.
# ---------------------------------------------------------------------------
if [ "$PI_DEV_ALL" = true ] && [ ${#PI_DEV_IMAGE_FILTERS[@]} -gt 0 ]; then
  echo "ERROR: --all cannot be combined with --image." >&2
  echo "       --all selects every declared image (${PI_DEV_BUILD_TARGETS[*]});" >&2
  echo "       --image selects named ones. Pick one." >&2
  exit 1
fi

# Selection is canonical's rule, not a second copy of it: cc_args_is_selected
# returns true for every ref while no --image was given, and for the named refs
# once one was. CC_ARGS_IMAGES is canonical's global; it is left at its
# source-time empty value when no --image was given, which is exactly the
# "everything" case.
if [ ${#PI_DEV_IMAGE_FILTERS[@]} -gt 0 ]; then
  # BLOCK-LEVEL SUPPRESSION, with the reason. CC_ARGS_IMAGES is canonical's
  # global and is read by cc_args_is_selected inside the sourced library, so a
  # single-file analysis cannot see its consumer. The split is the design: this
  # script owns the switch surface, canonical owns the selection rule.
  # Consumed by: canonical/lib/args.sh cc_args_is_selected, called through
  # pi_dev_selected below. Not a false positive to be deleted: clearing it would
  # leave the selector reading an empty list, which is the "everything" case.
  # shellcheck disable=SC2034
  CC_ARGS_IMAGES=("${PI_DEV_IMAGE_FILTERS[@]}")
fi

ENV_FILE="${REPO_ROOT}/.env.${ENV_NAME}.${ENV_MODE}"

if [ ! -f "$ENV_FILE" ]; then echo "ERROR: Environment file not found: $ENV_FILE" >&2; exit 1; fi

echo "Loading environment from: $ENV_FILE"

# Environment files use shell assignment syntax, including comments.
source "$ENV_FILE"

if [[ -f "$REPO_ROOT/proxy/npmrc" ]]; then
  NPM_CONFIG_FILE="$REPO_ROOT/proxy/npmrc"
fi

# ---------------------------------------------------------------------------
# Registry selection: the PREFIX is derived from canonical, never restated here.
#
# Which registry a CLASS means is declared once, in canonical's
# contracts/registries.json, and the prefix is obtained through canonical's own
# helper. Neither this script nor an env file may restate a host, a folder or a
# fused reference: a restatement is a second answer that is free to disagree
# with the first. There is deliberately NO repo-local fallback — a missing
# submodule fails the run instead of resolving to a remembered host.
#
# This runs BEFORE the env file is sourced, so a class declared in an env file
# is read and an endpoint left there cannot win.
# ---------------------------------------------------------------------------
PI_DEV_CC_REGISTRY_CLASS="$REPO_ROOT/canonical/lib/registry_class.sh"
if [ ! -f "$PI_DEV_CC_REGISTRY_CLASS" ]; then
  echo "ERROR: canonical registry-class library missing: $PI_DEV_CC_REGISTRY_CLASS" >&2
  echo "       The registry prefix is derived from canonical; there is no repo-local fallback." >&2
  echo "       Run 'git submodule update --init canonical' and retry." >&2
  exit 1
fi
# shellcheck source=/dev/null
source "$PI_DEV_CC_REGISTRY_CLASS"

# The env file may NAME a class below (PI_DEV_REGISTRY_TARGET); it may not
# declare an endpoint. A class named here is read because the env file is sourced
# before the default below is applied.

# A CLASS is selected; the endpoint comes from canonical. Nothing reads an
# endpoint variable and nothing supplies a default endpoint: an unknown class
# and a declared-but-unconfigured class both fail closed with canonical's own
# message, and a repo-local value here would be the fallback this block
# exists to refuse.
# Precedence, stated because it is a decision and not an accident:
#   an explicit --target on the command line WINS over the env-file variable,
#   the env-file variable keeps its own value when no --target is given, and
#   PRIVATE remains the default when neither is given.
# All three feed the same canonical derivation below, so --target is honoured by
# the code path the variable already uses: no second endpoint, no second default.
if [ -n "$PI_DEV_TARGET_CLASS" ]; then
  PI_DEV_REGISTRY_TARGET="$PI_DEV_TARGET_CLASS"
else
  PI_DEV_REGISTRY_TARGET="${PI_DEV_REGISTRY_TARGET:-PRIVATE}"
fi
if ! PI_DEV_BASE_REGISTRY_PREFIX="$(cc_registry_class_prefix "$PI_DEV_REGISTRY_TARGET")"; then
  echo "ERROR: cannot derive a registry prefix for class '$PI_DEV_REGISTRY_TARGET'." >&2
  echo "       canonical/contracts/registries.json is the only authority; no repo-local default." >&2
  exit 1
fi
if [ -z "$PI_DEV_BASE_REGISTRY_PREFIX" ]; then
  echo "ERROR: canonical returned an empty registry prefix for class '$PI_DEV_REGISTRY_TARGET'" >&2
  exit 1
fi

if [ "$ENV_MODE" = local ]; then
  BUILD_BASE_IMAGE="${BUILD_BASE_IMAGE:-moody-ai-base:latest}"
  JAVA_SOURCE_IMAGE="${JAVA_SOURCE_IMAGE:-eclipse-temurin:25-jdk}"
  BUILDKIT_SYNTAX="${BUILDKIT_SYNTAX:-docker/dockerfile:1.7}"
  MOODY_NODE_VERSION="${MOODY_NODE_VERSION:-22}"
  MOODY_JAVA_VERSION="${MOODY_JAVA_VERSION:-25}"
fi

if [ -z "$BUILD_BASE_IMAGE" ]; then echo "ERROR: BUILD_BASE_IMAGE not set in $ENV_FILE" >&2; exit 1; fi
if [ -z "$JAVA_SOURCE_IMAGE" ]; then
  echo "ERROR: JAVA_SOURCE_IMAGE must be set to a fully qualified corporate image reference in $ENV_FILE (no public fallback)" >&2
  exit 1
fi
if [ -z "$BUILDKIT_SYNTAX" ]; then
  echo "ERROR: BUILDKIT_SYNTAX must be set to a fully qualified corporate Dockerfile frontend reference in $ENV_FILE (no public fallback)" >&2
  exit 1
fi
if [ -z "$MOODY_NODE_VERSION" ]; then echo "ERROR: MOODY_NODE_VERSION not set in $ENV_FILE" >&2; exit 1; fi
if [ -z "$MOODY_JAVA_VERSION" ]; then echo "ERROR: MOODY_JAVA_VERSION not set in $ENV_FILE" >&2; exit 1; fi

PI_DEV_BASE_IMAGE_NAME="${PI_DEV_BASE_IMAGE_NAME:-platform-pi-dev-base}"
PI_DEV_AGENT_IMAGE_NAME="${PI_DEV_AGENT_IMAGE_NAME:-platform-pi-dev-agent}"
PI_DEV_IMAGE_TAG="${PI_DEV_IMAGE_TAG:-latest}"
PI_CODING_AGENT_VERSION="${PI_CODING_AGENT_VERSION:-latest}"
INSTALL_PLAYWRIGHT=true
if [ "$ENV_MODE" = corporate ]; then
  INSTALL_PLAYWRIGHT=false
fi

AGENT_SECRET_ARGS=()
if [ "$ENV_MODE" = corporate ] && [ -z "${NPM_CONFIG_FILE:-}" ]; then
  echo "ERROR: proxy/npmrc or NPM_CONFIG_FILE must be configured for corporate agent builds (no public fallback)" >&2
  exit 1
fi
if [ -n "${NPM_CONFIG_FILE:-}" ]; then
  if [ ! -f "$NPM_CONFIG_FILE" ] || [ ! -r "$NPM_CONFIG_FILE" ]; then
    echo "ERROR: NPM_CONFIG_FILE must name a readable regular file: $NPM_CONFIG_FILE" >&2
    exit 1
  fi
  AGENT_SECRET_ARGS=(--secret "id=npmrc,src=$NPM_CONFIG_FILE")
fi

# ---------------------------------------------------------------------------
# --source: the class this repository's DEPENDENCIES resolve from.
#
# WHAT THIS AXIS COVERS, stated rather than over-claimed. The only dependency
# channel this SCRIPT configures is npm: it mounts proxy/npmrc (or NPM_CONFIG_FILE)
# as the `npmrc` build secret, or mounts nothing and lets the build resolve from
# the public registry. pip is a SECOND channel this script does not touch — the
# base Dockerfile accepts PIP_INDEX_URL and friends as ARGs and this script never
# passes them — so --source says nothing about pip and must not be read as if it
# did. Canonical declares no package-index class, so nothing here derives an
# endpoint; the class only selects between branches this script already has.
#
# A class this repository cannot honour is REFUSED with the reason rather than
# accepted-and-ignored.
# ---------------------------------------------------------------------------
if [ -n "$PI_DEV_SOURCE_CLASS" ]; then
  case "$PI_DEV_SOURCE_CLASS" in
    CORPORATE)
      echo "ERROR: --source $PI_DEV_SOURCE_CLASS is not supported by this repository." >&2
      echo "       canonical/contracts/registries.json declares the CORPORATE class with" >&2
      echo "       a null host, so no endpoint can be derived for it — the same fail-closed" >&2
      echo "       rule this script already applies to '--target CORPORATE'." >&2
      echo "       Use --source PRIVATE (the configured index) or --source PUBLIC." >&2
      exit 1 ;;
    PRIVATE)
      # The npm install must go through the configured index. When only the base
      # image is selected there is no npm install in this run, so there is
      # nothing to assert and the class is recorded without a requirement.
      if pi_dev_selected agent && [ -z "${NPM_CONFIG_FILE:-}" ]; then
        echo "ERROR: --source $PI_DEV_SOURCE_CLASS requires a configured npm index." >&2
        echo "       The agent image installs through proxy/npmrc, or NPM_CONFIG_FILE." >&2
        echo "       Neither is set, so the build would resolve from the public registry" >&2
        echo "       while the command line asked for the private class." >&2
        exit 1
      fi ;;
    PUBLIC)
      # A configured private index contradicts a public dependency source.
      # Withholding it silently would be a second answer disagreeing with the
      # first, so the contradiction is refused instead.
      if [ -n "${NPM_CONFIG_FILE:-}" ]; then
        echo "ERROR: --source $PI_DEV_SOURCE_CLASS contradicts the configured npm index" >&2
        echo "       ($NPM_CONFIG_FILE)." >&2
        echo "       A public dependency source means the agent build installs WITHOUT" >&2
        echo "       the npmrc secret. Unset NPM_CONFIG_FILE and remove proxy/npmrc, or" >&2
        echo "       use --source PRIVATE." >&2
        exit 1
      fi ;;
  esac
fi

# The images this run will build, in build order. Computed once and printed, so
# the selection is visible rather than inferable from which builds happened.
PI_DEV_SELECTED_TARGETS=()
for _t in ${PI_DEV_BUILD_TARGETS[@]+"${PI_DEV_BUILD_TARGETS[@]}"}; do
  if pi_dev_selected "$_t"; then
    PI_DEV_SELECTED_TARGETS+=("$_t")
  fi
done
unset _t

echo "=== Building moody-ai based pi-dev images ==="
echo "Mode: ${ENV_MODE:-local}"
echo "Env: $ENV_NAME"
echo "Registry class: $PI_DEV_REGISTRY_TARGET -> $PI_DEV_BASE_REGISTRY_PREFIX"
# No apostrophe inside the ${VAR:-default}: bash parses the default word even
# inside double quotes, so "repository's" opens a single-quoted string and the
# file fails to parse at EOF. Measured, not anticipated.
echo "Dependency source: ${PI_DEV_SOURCE_CLASS:-<unset: the configured npm index>}"
echo "Images: ${PI_DEV_SELECTED_TARGETS[*]}"
echo "BUILD_BASE_IMAGE: $BUILD_BASE_IMAGE"
echo "JAVA_SOURCE_IMAGE: $JAVA_SOURCE_IMAGE"
echo "BUILDKIT_SYNTAX: $BUILDKIT_SYNTAX"
echo "MOODY_NODE_VERSION: $MOODY_NODE_VERSION"
echo ""

COMMON_ARGS=(--build-arg BUILDKIT_SYNTAX="$BUILDKIT_SYNTAX" --build-arg BUILD_BASE_IMAGE="$BUILD_BASE_IMAGE" --build-arg MOODY_NODE_VERSION="$MOODY_NODE_VERSION" --build-arg MOODY_JAVA_VERSION="$MOODY_JAVA_VERSION")


PI_DEV_BASE_IMAGE_REF="${PI_DEV_BASE_REGISTRY_PREFIX}${PI_DEV_BASE_IMAGE_NAME}:${PI_DEV_IMAGE_TAG}"

# The base image is an INPUT this repo does not build: it must already be present
# locally. No pull is attempted, so there is no endpoint to resolve here.
# Gated on the selection: an agent-only run consumes the COMPOSED base reference
# as a build-arg and never inspects the local moody-ai image.
if pi_dev_selected base; then
  if ! docker image inspect "$BUILD_BASE_IMAGE" > /dev/null; then
    echo "ERROR: Cannot inspect local BUILD_BASE_IMAGE '$BUILD_BASE_IMAGE'. Build moody-ai from its sources using that project's own build instructions, then load/tag the image locally first. Check Docker daemon access if the image is already loaded. No pull will be attempted by this script." >&2
    exit 1
  fi

  echo "Building $PI_DEV_BASE_IMAGE_REF"
  docker build --file "$REPO_ROOT/docker/pi-dev-base/Dockerfile.pi-dev-base" "${COMMON_ARGS[@]}" \
    --build-arg JAVA_SOURCE_IMAGE="$JAVA_SOURCE_IMAGE" \
    --build-arg SSL_CERT_PATH="$SSL_CERT_PATH" --tag "$PI_DEV_BASE_IMAGE_REF" "$REPO_ROOT"
fi

# Everything below belongs to the AGENT image, so the whole block is gated on the
# selection: an agent-unselected run must not require the moody-ai submodule, must
# not touch vendor/moody-ai/extensions, and must not stage host manifests.
if pi_dev_selected agent; then

  # The agent image bakes the Moody-AI bundle from the moody-ai git submodule;
  # fail fast with a clear hint when it is not checked out (plain 'git clone'
  # leaves vendor/moody-ai empty and the COPY steps would fail obscurely).
  if [[ ! -f "$REPO_ROOT/vendor/moody-ai/.pi/skills/plan/SKILL.md" ]]; then
    echo "ERROR: moody-ai submodule is not checked out (vendor/moody-ai)." >&2
    echo "Run 'git submodule update --init vendor/moody-ai' and retry." >&2
    exit 1
  fi


  # Use the local moody-ai checkout as the source of truth for extensions when it
  # is available. The Docker build context is this repository, so sync extensions
  # into the vendored checkout before building the agent image.
  MOODY_AI_REPO_PATH="${MOODY_AI_REPO_PATH:-$HOME/gitrepos/moody-ai}"
  MOODY_AI_EXTENSIONS="$MOODY_AI_REPO_PATH/extensions"
  VENDORED_EXTENSIONS="$REPO_ROOT/vendor/moody-ai/extensions"
  if [[ -d "$MOODY_AI_EXTENSIONS" ]]; then
    rm -rf "$VENDORED_EXTENSIONS"
    mkdir -p "$VENDORED_EXTENSIONS"
    cp -R "$MOODY_AI_EXTENSIONS/." "$VENDORED_EXTENSIONS/"
    echo "Synced moody-ai extensions from $MOODY_AI_EXTENSIONS to vendor/moody-ai/extensions"
  else
    echo "moody-ai extensions not found at $MOODY_AI_EXTENSIONS; using vendored extensions as-is."
  fi

  # ── Repo dependency manifests ───────────────────────────────────────────────
  # The agent image bakes a TARGET-PLATFORM node_modules for bind-mounted repos whose
  # native optional deps are platform-specific (see "Repo dependency bundles" in
  # Dockerfile.pi-dev-agent). Only the manifests come from the host checkout; `npm ci`
  # runs inside the build so every binary matches the image's architecture. Staged
  # files land under docker/pi-dev-agent/repo-deps/ and are gitignored — never commit.
  stage_repo_dep_manifests() {
    local repo_name="$1"
    local source_dir="${GITREPOS_HOST_PATH%/}/${repo_name}"
    local staged_dir="$REPO_ROOT/docker/pi-dev-agent/repo-deps/${repo_name}"

    if [[ -z "${GITREPOS_HOST_PATH:-}" ]]; then
      echo "ERROR: GITREPOS_HOST_PATH is not set in $ENV_FILE; cannot stage dependency manifests for '$repo_name'." >&2
      exit 1
    fi
    if [[ ! -d "$source_dir" ]]; then
      echo "ERROR: Cannot stage dependency manifests for '$repo_name': $source_dir does not exist." >&2
      echo "Set GITREPOS_HOST_PATH in $ENV_FILE to the directory containing that checkout, or place package.json + package-lock.json manually under docker/pi-dev-agent/repo-deps/${repo_name}/ and re-run." >&2
      exit 1
    fi

    local f
    for f in package.json package-lock.json; do
      if [[ ! -f "$source_dir/$f" ]]; then
        echo "ERROR: $source_dir/$f not found (required to bake the '$repo_name' dependency bundle)." >&2
        exit 1
      fi
    done

    mkdir -p "$staged_dir"
    cp "$source_dir/package.json" "$source_dir/package-lock.json" "$staged_dir/"
    echo "Staged $repo_name manifests -> docker/pi-dev-agent/repo-deps/${repo_name}/ (from $source_dir)"
  }

  stage_repo_dep_manifests dq-made-easy-ui

  PI_DEV_AGENT_IMAGE_REF="${PI_DEV_BASE_REGISTRY_PREFIX}${PI_DEV_AGENT_IMAGE_NAME}:${PI_DEV_IMAGE_TAG}"

  echo "Building $PI_DEV_AGENT_IMAGE_REF"
  docker build --file "$REPO_ROOT/docker/pi-dev-agent/Dockerfile.pi-dev-agent" "${COMMON_ARGS[@]}" \
    ${AGENT_SECRET_ARGS[@]+"${AGENT_SECRET_ARGS[@]}"} \
    --build-arg INSTALL_PLAYWRIGHT="$INSTALL_PLAYWRIGHT" \
    --build-arg BASE_IMAGE="$PI_DEV_BASE_IMAGE_REF" \
    --build-arg PI_CODING_AGENT_VERSION="${PI_CODING_AGENT_VERSION}" \
    --tag "$PI_DEV_AGENT_IMAGE_REF" "$REPO_ROOT"

fi

echo "Done"
