#!/usr/bin/env python3
"""The build script must DERIVE its registry prefix from canonical, and must
HONOUR the contract CLI rather than advertising switches it does not implement.

WHAT THESE TESTS ASSERT, and why not the exit code alone.

A suite that checks only the build's exit status cannot tell a build that
delegated from one that restated an endpoint or skipped the derivation entirely:
measured on a sibling repo, a deliberately inert stand-in that did nothing but
exit 0 left an exit-code-only suite green. So the canonical dependency is
replaced by a MOCK that RECORDS what the build asked of it, and every assertion
here is on the recorded request and on the reference the build composed --
never on a return code standing in for behaviour.

The mock's prefix exists nowhere else in the tree. If the build stopped asking
canonical and started restating a host, the composed reference would carry the
restated string instead and the assertion would fail on its own name.

The registry is a DOCKER registry (canonical/lib/registry_class.sh). The
package indexes in scripts/pi_dev_agent.sh (pip / npm) are a different kind of
endpoint -- a package index URL, not an image reference -- and canonical declares
no package-index class, so they are deliberately NOT routed through this helper.

The second half of this module covers the CONTRACT CLI (--target, --source, --all,
--image, --push/--no-push). Those tests use canonical's REAL args library rather
than a mock, because the behaviour under test IS canonical's: a mocked parser
would certify the mock. The library is resolved across candidate checkouts and a
candidate that lacks the symbols under test is skipped, loudly, naming what was
looked for -- a silent skip is a green that examined nothing.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
BUILD_SCRIPT = 'scripts/build_dev_images.sh'

# The symbols the build script depends on from canonical/lib/args.sh. A checkout
# that predates them cannot serve the fixture, and a fixture built from one
# produces "command not found" that reads like a defect in the build script.
ARGS_REQUIRED_SYMBOLS = ('cc_args_class_validate', 'cc_args_is_selected')

# Candidate checkouts, ordered submodule-first: the consumer's own pinned
# canonical is the one that ships with the code under test.
ARGS_CANDIDATES = (
    ROOT / 'canonical/lib/args.sh',
    ROOT.parent / 'canonical-components/lib/args.sh',
)


def resolve_args_library():
    """Return the path of a canonical/lib/args.sh that HAS the symbols.

    Raises a clear message naming every candidate and the symbols looked for.
    """
    missing = []
    for candidate in ARGS_CANDIDATES:
        if not candidate.exists():
            missing.append(f'{candidate} (absent)')
            continue
        text = candidate.read_text()
        if all(sym in text for sym in ARGS_REQUIRED_SYMBOLS):
            return candidate
        missing.append(f'{candidate} (lacks {ARGS_REQUIRED_SYMBOLS})')
    raise RuntimeError(
        'no canonical/lib/args.sh carries the contract parser. Looked for '
        f'{ARGS_REQUIRED_SYMBOLS} in:\n  ' + '\n  '.join(missing)
    )

# The prefix the MOCK canonical library hands back. It is deliberately not a host
# any deployment uses: if the build ever stopped deriving its prefix through the
# library and started restating one, this string is the only place the
# difference is visible.
MOCK_REGISTRY_PREFIX = 'mockregistry.invalid/ci/'

# MOCK stand-in for canonical/lib/registry_class.sh, installed at the exact path
# the build reaches for. It records every query the build makes and refuses every
# class except the configured one, exactly as canonical's own helper does.
MOCK_REGISTRY_CLASS_SH = f'''\
# MOCK of canonical/lib/registry_class.sh -- see MOCK_REGISTRY_PREFIX.
cc_registry_class_prefix() {{
  printf 'prefix %s\\n' "$1" >> "$TEST_CANONICAL_LOG"
  case "$1" in
    PRIVATE) printf '{MOCK_REGISTRY_PREFIX}' ;;
    PUBLIC) printf 'publicmock.invalid/' ;;
    *) printf 'MOCK: unknown registry class: %s\\n' "$1" >&2; return 1 ;;
  esac
}}
'''

ENV_TEMPLATE = (
    'BUILD_BASE_IMAGE=moody-ai-base:latest\n'
    'JAVA_SOURCE_IMAGE=eclipse-temurin:25-jdk\n'
    'BUILDKIT_SYNTAX=docker/dockerfile:1.7\n'
    'MOODY_NODE_VERSION=22\n'
    'MOODY_JAVA_VERSION=25\n'
    'PI_DEV_BASE_IMAGE_NAME=platform-pi-dev-base\n'
    'PI_DEV_AGENT_IMAGE_NAME=platform-pi-dev-agent\n'
    'PI_DEV_IMAGE_TAG=latest\n'
)


@pytest.fixture
def build_repo(tmp_path):
    """A synthetic repo root holding the real build script, a mock canonical
    tree and a fake docker that records every invocation."""
    root = tmp_path / 'pi-dev-agent'
    root.mkdir()
    # mkdir the script's directory FIRST: copy2 does not create parents.
    (root / 'scripts').mkdir()
    shutil.copy2(ROOT / BUILD_SCRIPT, root / BUILD_SCRIPT)

    (root / 'canonical/lib').mkdir(parents=True)
    (root / 'canonical/lib/registry_class.sh').write_text(MOCK_REGISTRY_CLASS_SH)
    # canonical's REAL args library: the build script's --target/--source
    # behaviour IS canonical's, so a stand-in here would certify the stand-in.
    shutil.copy2(resolve_args_library(), root / 'canonical/lib/args.sh')

    # The build stops with a clear error until the moody-ai submodule is checked
    # out, so the fixture satisfies that precondition. It is a precondition of the
    # AGENT image only; the base-image build and every assertion above it are
    # reached before this point either way.
    vendor_skills = root / 'vendor/moody-ai/.pi/skills/plan'
    vendor_skills.mkdir(parents=True)
    (vendor_skills / 'SKILL.md').write_text('# fixture\n')

    # The build also stages a sibling repo's package manifests out of
    # GITREPOS_HOST_PATH before building the agent image. Neither that staging nor
    # the sibling checkout has anything to do with registry delegation, so the
    # fixture supplies a minimal stand-in rather than reaching into the host.
    host = tmp_path / 'host'
    sibling = host / 'dq-made-easy-ui'
    sibling.mkdir(parents=True)
    (sibling / 'package.json').write_text('{}\n')
    (sibling / 'package-lock.json').write_text('{}\n')

    (root / '.env.dev.local').write_text(ENV_TEMPLATE)

    bin_dir = tmp_path / 'bin'
    bin_dir.mkdir()
    # The fake docker. It records every invocation -- that is the only evidence a
    # reference was composed from the derived prefix rather than restated.
    # `image inspect` succeeds, because the build treats the base image as an
    # INPUT that must already be local and hard-errors when it is not.
    docker = bin_dir / 'docker'
    docker.write_text(
        '#!/bin/sh\n'
        'printf \'docker %s\\n\' "$*" >> "$TEST_DOCKER_LOG"\n'
        'exit 0\n'
    )
    docker.chmod(0o755)

    env = {
        **os.environ,
        'PATH': f'{bin_dir}:{os.environ["PATH"]}',
        'TEST_CANONICAL_LOG': str(root / 'canonical.log'),
        'TEST_DOCKER_LOG': str(root / 'docker.log'),
        'GITREPOS_HOST_PATH': str(tmp_path / 'host'),
    }
    return root, env


def read_log(root, name):
    """Read a recorded log, returning [] when the run wrote none.

    Reading a missing log raises FileNotFoundError, which buries the assertion
    under an I/O error. The interesting fact about an absent log is that NOTHING
    was recorded -- which is exactly what a build that stopped delegating
    produces -- so it must surface as an empty list and fail the assertion next
    to it, in words that name the query.
    """
    path = root / name
    if not path.exists():
        return []
    return path.read_text().splitlines()


def clear_logs(root):
    """Remove the recorded logs so the NEXT run's log describes only that run.

    The fake docker APPENDS, so two invocations against one fixture root would
    otherwise leave the second run's assertions reading the first run's calls --
    which makes a narrowing test pass on a build that never narrowed.
    """
    for name in ('docker.log', 'canonical.log'):
        path = root / name
        if path.exists():
            path.unlink()


def run_build(build_repo, *args, **env_override):
    root, env = build_repo
    clear_logs(root)
    if env_override:
        env = dict(env, **env_override)
    return subprocess.run(
        [str(root / BUILD_SCRIPT), *args],
        capture_output=True, text=True, env=env, cwd=str(root),
    )


# ---------------------------------------------------------------------------
# The derivation is a REAL derivation: the reference carries the prefix the
# mock returned, which is a string that exists nowhere in the repository.
# ---------------------------------------------------------------------------


def test_build_asks_canonical_for_the_prefix(build_repo):
    """The build QUERIES canonical exactly once for the selected class.

    The assertion is on the recorded request, not on an exit code: a build that
    never asked would leave the log empty even though it exited 0.
    """
    root, _ = build_repo
    result = run_build(build_repo, '--local', '--env', 'dev')
    assert result.returncode == 0, result.stdout + result.stderr

    queries = read_log(root, 'canonical.log')
    assert queries == ['prefix PRIVATE'], f'canonical queries recorded: {queries!r}'


def test_composed_image_refs_carry_the_derived_prefix(build_repo):
    """Both image tags AND the base-image pull carry the mock's prefix.

    Neither half is satisfiable by a build that restated an endpoint: the mock's
    prefix appears nowhere in the source tree, so it can only reach these
    references by way of the call above.
    """
    root, _ = build_repo
    result = run_build(build_repo, '--local', '--env', 'dev')
    assert result.returncode == 0, result.stdout + result.stderr

    docker_log = '\n'.join(read_log(root, 'docker.log'))
    base_ref = f'{MOCK_REGISTRY_PREFIX}platform-pi-dev-base:latest'
    agent_ref = f'{MOCK_REGISTRY_PREFIX}platform-pi-dev-agent:latest'

    assert f'--tag {base_ref}' in docker_log, docker_log
    assert f'--tag {agent_ref}' in docker_log, docker_log
    # The agent image is built FROM the base image, so the handoff must carry the
    # same derived reference rather than a bare local name.
    assert f'--build-arg BASE_IMAGE={base_ref}' in docker_log, docker_log


def test_no_registry_endpoint_is_restated_in_the_build_script(build_repo):
    """The build script names no registry host of its own.

    A negative control with teeth: the mock's prefix and the workspace's real
    private host are both absent from the script's own bytes, so the prefix in
    the references above cannot have come from a literal.
    """
    text = (ROOT / BUILD_SCRIPT).read_text()
    assert 'jacloud.site' not in text, 'a registry host is restated in the script'
    assert MOCK_REGISTRY_PREFIX not in text


# ---------------------------------------------------------------------------
# Fail closed. An unanswerable class must NOT resolve to a remembered host.
# ---------------------------------------------------------------------------


def test_unconfigured_class_fails_closed_naming_canonical_config(build_repo):
    """CORPORATE is declared but NOT configured, so the run dies.

    This is the assertion that separates a derivation from a lookup with a
    default: a script that fell back to a host would exit 0 here.
    """
    root, env = build_repo
    (root / '.env.dev.local').write_text(ENV_TEMPLATE + 'PI_DEV_REGISTRY_TARGET=CORPORATE\n')
    env['PI_DEV_REGISTRY_TARGET'] = 'CORPORATE'

    result = subprocess.run(
        [str(root / BUILD_SCRIPT), '--local', '--env', 'dev'],
        capture_output=True, text=True, env=env, cwd=str(root),
    )
    assert result.returncode != 0
    assert 'CORPORATE' in result.stderr, result.stderr
    assert 'registries.json' in result.stderr, result.stderr
    # Nothing was built: the run died before the first docker invocation.
    assert read_log(root, 'docker.log') == [], 'the build ran docker despite refusing the class'


def test_unknown_class_fails_closed(build_repo):
    root, env = build_repo
    env['PI_DEV_REGISTRY_TARGET'] = 'NO_SUCH_CLASS'
    result = subprocess.run(
        [str(root / BUILD_SCRIPT), '--local', '--env', 'dev'],
        capture_output=True, text=True, env=env, cwd=str(root),
    )
    assert result.returncode != 0
    assert 'NO_SUCH_CLASS' in result.stderr, result.stderr
    assert read_log(root, 'docker.log') == [], 'the build ran docker despite refusing the class'


def test_missing_canonical_library_fails_closed_with_no_fallback(build_repo):
    """A missing submodule is an error, not a permission to remember a host."""
    root, _ = build_repo
    (root / 'canonical/lib/registry_class.sh').unlink()

    result = run_build(build_repo, '--local', '--env', 'dev')
    assert result.returncode != 0
    assert 'no repo-local fallback' in result.stderr, result.stderr


def test_public_class_selects_a_different_prefix(build_repo):
    """The class is the input; the endpoint is canonical's answer.

    The same script under a different class produces a different reference, which
    a restated endpoint could not do.
    """
    root, _ = build_repo
    (root / '.env.dev.local').write_text(ENV_TEMPLATE + 'PI_DEV_REGISTRY_TARGET=PUBLIC\n')

    result = run_build(build_repo, '--local', '--env', 'dev')
    assert result.returncode == 0, result.stdout + result.stderr

    assert read_log(root, 'canonical.log') == ['prefix PUBLIC']
    docker_log = '\n'.join(read_log(root, 'docker.log'))
    assert f'--tag publicmock.invalid/platform-pi-dev-base:latest' in docker_log, docker_log
    assert MOCK_REGISTRY_PREFIX not in docker_log, docker_log


def test_the_script_under_test_is_the_repository_copy(build_repo):
    """Guard against the fixture silently testing a stale copy.

    A fixture built before an edit produces byte-identical output from two
    different scripts. This pins the copy under test to the real file.
    """
    root, _ = build_repo
    assert (root / BUILD_SCRIPT).read_bytes() == (ROOT / BUILD_SCRIPT).read_bytes()


# ---------------------------------------------------------------------------
# The contract CLI. Every switch either changes what the run does, or is
# refused with a message naming why. An accepted-and-ignored switch is not
# allowed here: it advertises a capability the build lacks.
#
# Every negative assertion is paired with a positive control that RUNS, so a
# "no docker invocation was recorded" that would also hold for a build which
# never started cannot pass on its own.
# ---------------------------------------------------------------------------

# A readable npmrc stand-in for the PRIVATE dependency source. It is not a
# credential and not a real registry: the build only checks the path exists and
# is readable, then passes it as a build secret.
NPMRC_STANDIN = '# stand-in npmrc for the fixture\n'


def write_npmrc(root):
    path = root / 'proxy-npmrc-standin'
    path.write_text(NPMRC_STANDIN)
    return str(path)


def test_target_flag_selects_the_class_the_env_file_does_not(build_repo):
    """--target WINS over the env file's PI_DEV_REGISTRY_TARGET.

    The env file names PUBLIC and the command line names private, in LOWERCASE.
    A script that ignored --target would compose the PUBLIC reference; one that
    normalised nothing would refuse. Both outcomes are visible in the reference.
    """
    root, _ = build_repo
    (root / '.env.dev.local').write_text(ENV_TEMPLATE + 'PI_DEV_REGISTRY_TARGET=PUBLIC\n')

    result = run_build(build_repo, '--local', '--env', 'dev',
                       '--target', 'private', '--image', 'base')
    assert result.returncode == 0, result.stdout + result.stderr

    queries = read_log(root, 'canonical.log')
    assert queries == ['prefix PRIVATE'], f'canonical queries recorded: {queries!r}'
    docker_log = '\n'.join(read_log(root, 'docker.log'))
    assert f'--tag {MOCK_REGISTRY_PREFIX}platform-pi-dev-base:latest' in docker_log, docker_log
    assert 'publicmock.invalid' not in docker_log, \
        'the env-file class won over an explicit --target'


def test_target_defaults_to_the_env_file_variable_when_absent(build_repo):
    """The control for the test above: no --target means the env file decides.

    Without this pair, the precedence test could pass on a script that hard-coded
    PRIVATE and ignored both the flag and the variable.
    """
    root, _ = build_repo
    (root / '.env.dev.local').write_text(ENV_TEMPLATE + 'PI_DEV_REGISTRY_TARGET=PUBLIC\n')

    result = run_build(build_repo, '--local', '--env', 'dev', '--image', 'base')
    assert result.returncode == 0, result.stdout + result.stderr

    assert read_log(root, 'canonical.log') == ['prefix PUBLIC']
    docker_log = '\n'.join(read_log(root, 'docker.log'))
    assert '--tag publicmock.invalid/platform-pi-dev-base:latest' in docker_log, docker_log
    assert MOCK_REGISTRY_PREFIX not in docker_log, docker_log


def test_target_refuses_a_value_outside_the_canonical_vocabulary(build_repo):
    """`local` is not a class. The refusal is canonical's and names the switch."""
    root, _ = build_repo
    result = run_build(build_repo, '--local', '--env', 'dev', '--target', 'local')
    assert result.returncode != 0
    assert '--target' in result.stderr, result.stderr
    assert 'PRIVATE CORPORATE PUBLIC' in result.stderr, result.stderr
    assert read_log(root, 'docker.log') == [], 'docker ran despite refusing the class'


def test_source_private_is_accepted_when_an_index_is_configured(build_repo):
    """--source PRIVATE normalises to PRIVATE and the npmrc secret is mounted.

    The positive control for every --source refusal below: the same flag on the
    same fixture with an index present exits 0 and mounts the secret.
    """
    root, _ = build_repo
    npmrc = write_npmrc(root)

    result = run_build(build_repo, '--local', '--env', 'dev',
                       '--source', 'private', NPM_CONFIG_FILE=npmrc)
    assert result.returncode == 0, result.stdout + result.stderr
    assert 'Dependency source: PRIVATE' in result.stdout, result.stdout
    assert f'--secret id=npmrc,src={npmrc}' in '\n'.join(read_log(root, 'docker.log'))


def test_source_private_is_refused_when_no_index_is_configured(build_repo):
    """The private class cannot be honoured without an index, and says so.

    Accepting it would let the build resolve from the public registry while the
    command line asked for the private one.
    """
    root, _ = build_repo
    result = run_build(build_repo, '--local', '--env', 'dev', '--source', 'private')
    assert result.returncode != 0
    assert 'PRIVATE' in result.stderr, result.stderr
    assert read_log(root, 'docker.log') == [], 'docker ran despite refusing the class'


def test_source_local_is_refused_as_not_a_class(build_repo):
    """`local` is a profile, not a dependency-source class."""
    root, _ = build_repo
    result = run_build(build_repo, '--local', '--env', 'dev', '--source', 'local')
    assert result.returncode != 0
    assert '--source' in result.stderr, result.stderr
    assert 'PRIVATE CORPORATE PUBLIC' in result.stderr, result.stderr
    assert read_log(root, 'docker.log') == [], 'docker ran despite refusing the class'


def test_source_corporate_is_refused_naming_canonical_config(build_repo):
    """CORPORATE is declared but NOT configured in canonical's registries.json."""
    root, _ = build_repo
    result = run_build(build_repo, '--local', '--env', 'dev', '--source', 'CORPORATE')
    assert result.returncode != 0
    assert 'registries.json' in result.stderr, result.stderr
    assert read_log(root, 'docker.log') == [], 'docker ran despite refusing the class'


def test_source_public_builds_without_the_secret_and_the_control_mounts_it(build_repo):
    """--source PUBLIC withholds the npmrc; the paired control proves the check bites.

    The negative half alone would also pass on a build that never mounted a
    secret at all, so the same fixture WITH an npmrc is asserted to mount it and
    to refuse the contradiction.
    """
    root, _ = build_repo
    result = run_build(build_repo, '--local', '--env', 'dev', '--source', 'public')
    assert result.returncode == 0, result.stdout + result.stderr
    assert 'Dependency source: PUBLIC' in result.stdout, result.stdout
    assert 'id=npmrc' not in '\n'.join(read_log(root, 'docker.log'))

    npmrc = write_npmrc(root)
    refused = run_build(build_repo, '--local', '--env', 'dev',
                        '--source', 'public', NPM_CONFIG_FILE=npmrc)
    assert refused.returncode != 0, refused.stdout + refused.stderr
    assert npmrc in refused.stderr, refused.stderr
    assert read_log(root, 'docker.log') == [], 'docker ran despite the contradiction'


def test_all_and_image_cannot_be_combined(build_repo):
    root, _ = build_repo
    result = run_build(build_repo, '--local', '--env', 'dev',
                       '--all', '--image', 'base')
    assert result.returncode != 0
    assert '--all' in result.stderr and '--image' in result.stderr, result.stderr
    assert read_log(root, 'docker.log') == [], 'docker ran despite the contradiction'


def test_image_narrows_the_build_to_the_named_image(build_repo):
    """--image base builds ONLY the base image; --image agent ONLY the agent one.

    Both directions are asserted, because a filter that always built everything
    and one that always built nothing would each satisfy one half alone.
    """
    root, _ = build_repo
    result = run_build(build_repo, '--local', '--env', 'dev', '--image', 'base')
    assert result.returncode == 0, result.stdout + result.stderr
    base_only = '\n'.join(read_log(root, 'docker.log'))
    assert 'platform-pi-dev-base:latest' in base_only, base_only
    assert 'platform-pi-dev-agent' not in base_only, base_only

    result2 = run_build(build_repo, '--local', '--env', 'dev', '--image', 'agent')
    assert result2.returncode == 0, result2.stdout + result2.stderr
    agent_only = '\n'.join(read_log(root, 'docker.log'))
    assert 'platform-pi-dev-agent:latest' in agent_only, agent_only
    # The base image is an INPUT to the agent build, not a build target here.
    assert 'Dockerfile.pi-dev-base' not in agent_only, agent_only


def test_image_value_is_validated_against_the_declared_images(build_repo):
    root, _ = build_repo
    result = run_build(build_repo, '--local', '--env', 'dev', '--image', 'nosuchimage')
    assert result.returncode != 0
    assert 'nosuchimage' in result.stderr, result.stderr
    # The message names what IS declared, so a typo is actionable.
    assert 'base' in result.stderr and 'agent' in result.stderr, result.stderr
    assert read_log(root, 'docker.log') == [], 'docker ran despite refusing the value'


def test_all_selects_every_declared_image(build_repo):
    """--all is not a no-op: it is the explicit form of the default selection."""
    root, _ = build_repo
    result = run_build(build_repo, '--local', '--env', 'dev', '--all')
    assert result.returncode == 0, result.stdout + result.stderr
    assert 'Images: base agent' in result.stdout, result.stdout
    docker_log = '\n'.join(read_log(root, 'docker.log'))
    assert 'Dockerfile.pi-dev-base' in docker_log, docker_log
    assert 'Dockerfile.pi-dev-agent' in docker_log, docker_log


def test_push_and_no_push_are_refused_with_a_reason(build_repo):
    """Neither switch is accepted: this repository has no registry push path.

    Accepting either would advertise a capability the script does not have. The
    assertion is on the REASON, not only the exit status, so a switch refused for
    some unrelated cause cannot pass.
    """
    root, _ = build_repo
    for flag in ('--push', '--no-push'):
        result = run_build(build_repo, '--local', '--env', 'dev', flag)
        assert result.returncode != 0, f'{flag} was accepted'
        assert flag in result.stderr, result.stderr
        assert 'does not' in result.stderr, result.stderr
        assert read_log(root, 'docker.log') == [], f'docker ran after refusing {flag}'


def test_missing_canonical_args_library_fails_closed_with_no_fallback(build_repo):
    """A missing parser is an error, not a licence to guess the vocabulary."""
    root, _ = build_repo
    (root / 'canonical/lib/args.sh').unlink()

    result = run_build(build_repo, '--local', '--env', 'dev')
    assert result.returncode != 0
    assert 'no repo-local parser' in result.stderr, result.stderr


def test_a_canonical_checkout_without_the_parser_fails_legibly(build_repo):
    """A stale submodule names the missing SYMBOL and the remedy.

    The failure mode this replaces is `cc_args_class_validate: command not found`
    at the first --target, which does not say which file is at fault or what to
    do about it.
    """
    root, _ = build_repo
    (root / 'canonical/lib/args.sh').write_text(
        '# A canonical checkout that predates the contract parser.\n'
        'CC_ARGS_TARGET=""\n'
    )

    result = run_build(build_repo, '--local', '--env', 'dev', '--target', 'private')
    assert result.returncode != 0
    assert 'cc_args_class_validate' in result.stderr, result.stderr
    assert 'Bump the submodule' in result.stderr, result.stderr
    assert 'command not found' not in result.stderr, \
        'the stale-dependency guard did not fire'


if __name__ == '__main__':
    raise SystemExit(pytest.main([__file__, '-v']))