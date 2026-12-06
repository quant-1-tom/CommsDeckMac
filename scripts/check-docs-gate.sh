#!/bin/sh
# Documentation release gate (BASE-05).
#
# Verifies that docs/CAPABILITY_MATRIX.md exists, is dated, matches VERSION,
# links its evidence, and agrees with the role table in docs/PROVIDER_ROLES.md.
#
#   sh scripts/check-docs-gate.sh            # PR mode: evidence + matrix checks
#   sh scripts/check-docs-gate.sh --release  # release mode: also checks that
#                                            # docs/RELEASE_PROVENANCE.md matches
#                                            # the VERSION file and git HEAD
#
# Set DOCS_GATE_BASE_REF (e.g. main) to also fail when a capability source file
# changed against that base without a CAPABILITY_MATRIX.md update. The CI
# workflow .github/workflows/docs-release-gate.yml sets it on pull requests.

set -u

status=0
err() {
	echo "docs-gate: FAIL: $*" >&2
	status=1
}
ok() {
	echo "docs-gate: OK: $*"
}

repo=$(git rev-parse --show-toplevel 2>/dev/null) || {
	echo "docs-gate: FAIL: not inside a git repository" >&2
	exit 1
}
cd "$repo" || exit 1

mode=pr
if [ "${1:-}" = "--release" ]; then
	mode=release
fi

MATRIX=docs/CAPABILITY_MATRIX.md
PROVENANCE=docs/RELEASE_PROVENANCE.md
VERSION_FILE=VERSION

# Capability source files whose changes require a matrix update. Keep in step
# with the list documented in docs/CAPABILITY_MATRIX.md.
CAPABILITY_FILES="docs/PROVIDER_ROLES.md VERSION \
Sources/CommsDeckCore/Seats.swift \
Sources/CommsDeckCore/Subagents.swift \
Sources/CommsDeckCore/SubagentStore.swift \
Sources/CommsDeckCore/AgentTools.swift \
Sources/CommsDeckCore/AgentSandbox.swift \
Sources/CommsDeckCore/CodexSandbox.swift \
Sources/CommsDeckCore/OrbitBudget.swift \
Sources/CommsDeckCore/GrokTurn.swift \
Sources/CommsDeckCore/CodexTurn.swift \
Sources/CommsDeckCore/ClaudeCLI.swift \
Sources/CommsDeckCore/VibeTurn.swift \
Sources/CommsDeckCore/DevinTurn.swift \
Sources/CommsDeckCore/Pilot.swift"

EVIDENCE_FILES="$MATRIX $PROVENANCE docs/PROVIDER_ROLES.md docs/BASELINE.md \
.github/workflows/self-check.yml .github/workflows/docs-release-gate.yml \
scripts/check-docs-gate.sh"

for f in $EVIDENCE_FILES; do
	[ -f "$f" ] || err "missing evidence file: $f"
done

version=$(cat "$VERSION_FILE" 2>/dev/null)
if [ -z "$version" ]; then
	err "VERSION file is missing or empty"
	version=UNKNOWN
fi

if [ -f "$MATRIX" ]; then
	grep -Eq '^\s*[-*] \*\*Verified:\*\* [0-9]{4}-[0-9]{2}-[0-9]{2}' "$MATRIX" ||
		err "$MATRIX has no 'Verified: YYYY-MM-DD' line"
	grep -Eq '^\s*[-*] \*\*Version checked:\*\* [0-9]+\.[0-9]+\.[0-9]+' "$MATRIX" ||
		err "$MATRIX has no 'Version checked: X.Y.Z' line"
	grep -Fq "**Version checked:** $version" "$MATRIX" ||
		err "$MATRIX was not re-verified for VERSION $version (stale matrix)"
	for link in docs/PROVIDER_ROLES.md docs/BASELINE.md .github/workflows/self-check.yml; do
		grep -q "$link" "$MATRIX" || err "$MATRIX does not link evidence file $link"
	done
else
	err "missing capability matrix: $MATRIX"
fi

# The role table in the matrix must agree with docs/PROVIDER_ROLES.md.
role_rows() {
	awk -F'|' '
		/^## Role matrix/ { sec = 1; next }
		/^## / { sec = 0 }
		sec && /^\| (Claude|Codex|Grok|Vibe|Devin|Gravity|Lumo)[[:space:]]*\|/ {
			p = $2; a = $3; pi = $4; o = $5; s = $6
			gsub(/[[:space:]*]/, "", p); gsub(/[[:space:]*]/, "", a)
			gsub(/[[:space:]*]/, "", pi); gsub(/[[:space:]*]/, "", o)
			gsub(/[[:space:]*]/, "", s)
			print p ":" a ":" pi ":" o ":" s
		}
	' "$1" | sort
}

if [ -f "$MATRIX" ] && [ -f docs/PROVIDER_ROLES.md ]; then
	roles_doc=$(role_rows docs/PROVIDER_ROLES.md)
	roles_matrix=$(role_rows "$MATRIX")
	if [ -z "$roles_doc" ]; then
		err "could not read provider role rows from docs/PROVIDER_ROLES.md"
	elif [ "$roles_doc" != "$roles_matrix" ]; then
		err "$MATRIX pilot/orbital/suborbital rows disagree with docs/PROVIDER_ROLES.md"
		printf '%s\n' "docs-gate:       PROVIDER_ROLES.md:" \
			"$(printf '%s\n' "$roles_doc" | sed 's/^/docs-gate:         /')" \
			"docs-gate:       $MATRIX:" \
			"$(printf '%s\n' "$roles_matrix" | sed 's/^/docs-gate:         /')" >&2
	fi
fi

if [ "$mode" = release ]; then
	if [ -f "$PROVENANCE" ]; then
		head_sha=$(git rev-parse HEAD 2>/dev/null)
		if [ -n "$head_sha" ]; then
			grep -Fq '| Repo version (`VERSION`) | '"$version"' |' "$PROVENANCE" ||
				err "$PROVENANCE does not record VERSION $version (stale provenance)"
			grep -Fq '`'"$head_sha"'`' "$PROVENANCE" ||
				err "$PROVENANCE does not record current HEAD $head_sha (stale provenance)"
		else
			err "could not read git HEAD"
		fi
		grep -Eq '^\| Recorded \| [0-9]{4}-[0-9]{2}-[0-9]{2} \|' "$PROVENANCE" ||
			err "$PROVENANCE has no 'Recorded | YYYY-MM-DD' row"
	else
		err "missing release provenance: $PROVENANCE"
	fi
fi

# PR mode (when a base is given): capability changes require a matrix update.
base_ref=${DOCS_GATE_BASE_REF:-}
if [ -n "$base_ref" ]; then
	if git rev-parse --verify --quiet "origin/$base_ref" >/dev/null 2>&1; then
		merge_base=$(git merge-base "origin/$base_ref" HEAD)
		changed=$(git diff --name-only "$merge_base" HEAD -- $CAPABILITY_FILES)
		if [ -n "$changed" ]; then
			if ! printf '%s\n' "$changed" | grep -qx 'docs/CAPABILITY_MATRIX.md'; then
				err "capability files changed without a $MATRIX update:" >&2
				printf '%s\n' "$changed" | sed 's/^/docs-gate:       /' >&2
			fi
		fi
	else
		err "cannot resolve pull request base ref origin/$base_ref"
	fi
fi

if [ "$status" -eq 0 ]; then
	ok "documentation gate passed (mode: $mode, VERSION: $version)"
else
	echo "docs-gate: FAILED (mode: $mode)" >&2
fi
exit $status
