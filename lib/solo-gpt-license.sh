#!/usr/bin/env bash
# solo-gpt-license.sh -- HOOK POINT of the SOLO GPT artifact: SOLO_LICENSE_CHECK.
#
# Contract (one paragraph). The purchase / licence decision is made server-side, on Hermes's end, and is NOT implemented
# here. install.sh of the SOLO GPT build sources this file after the preflight and before the first write of an install
# or repeat install (never for --uninstall) and calls `SOLO_LICENSE_CHECK`: rc 0 = licensed, any other rc = refuse, and
# install.sh then stops with nothing installed. The real file replaces this stub when the artifact is packaged for
# sale; it receives no arguments, may read the environment and the network, must print no secret, and must be fast and
# idempotent (it runs on every repeat install). This stub REFUSES unless the test environment sets
# SOLO_LICENSE_TEST_OK=1; the packaged real file must not honour that variable.
# SOLO_LICENSE_STUB=1 marks the stub: the test suite checks that the artifact still carries the refusing default.
SOLO_LICENSE_STUB=1
SOLO_LICENSE_CHECK() {
    [[ "${SOLO_LICENSE_TEST_OK:-}" == 1 ]] && return 0
    printf 'SOLO licence check: no licence (stub refuses by default).\n' >&2
    return 1
}
