# Grok and Claude release train

Prepared 2026-12-25. No package in this train has been published or tagged.
Run this procedure only after release authorization. Keep every cut on
`main`. Hex determines the last published version. Use the prepared version
below unless Hex has changed. Check local and remote tags before each cut.

## Order, working directory and lightweight tag

All directories are relative to the parent of the repositories.

| Order | Package | Hex before cut | Candidate | Tag on main | Publish directory |
| --- | --- | --- | --- | --- | --- |
| 1 | `execution_plane` | 0.3.4 | 0.3.5 | `execution_plane-v0.3.5` | `execution_plane/core/execution_plane` |
| 2 | `execution_plane_process` | 0.3.5 | 0.3.6 | `execution_plane_process-v0.3.6` | `execution_plane/runtimes/execution_plane_process` |
| 3 | `execution_plane_jsonrpc` | 0.2.4 | 0.2.5 | `execution_plane_jsonrpc-v0.2.5` | `execution_plane/protocols/execution_plane_jsonrpc` |
| 4 | `execution_plane_http` | 0.2.2 | 0.2.3 | `execution_plane_http-v0.2.3` | `execution_plane/protocols/execution_plane_http` |
| 5 | `cli_subprocess_core` | 0.11.0 | 0.12.0 | `v0.12.0` | `cli_subprocess_core` |
| 6 | `grok_cli_sdk` | none | 0.5.0 | `v0.5.0` | `grok_cli_sdk` |
| 7 | `claude_agent_sdk` | 0.21.3 | 0.21.4 | `v0.21.4` | `claude_agent_sdk` |
| 8 | `codex_sdk` | 0.23.0 | 0.23.1 | `v0.23.1` | `codex_sdk` |
| 9 | `antigravity_cli_sdk` | 0.6.0 | 0.6.1 | `v0.6.1` | `antigravity_cli_sdk` |
| 10 | `amp_sdk` | 0.9.2 | 0.9.3 | `v0.9.3` | `amp_sdk` |
| 11 | `agent_session_manager` | 0.17.11 | 0.18.0 | `v0.18.0` | `agent_session_manager` |
| 12 | `inference` | 0.6.3 | 0.6.4 | `v0.6.4` | `inference/apps/inference` |
| 13 | `prompt_runner_sdk` | 0.13.2 | 0.14.0 | `v0.14.0` | `prompt_runner_sdk` |

The four Execution Plane components share a repository. Each has its own
`{package}-v{version}` tag and HexDocs source reference. Different lock
commits can give them different tag targets. Standalone repositories use
`v{version}`. Both workspace roots are tooling only. Leave the historic Weld
monolith, SSE, WebSocket, node and operator terminal out of this release.

`grok_cli_sdk` 0.5.0 is the first release under this Hex name. The GitHub
repository retains its previous tags through v0.4.1. Leave retirement of
the predecessor package for a separate decision.

## Preflight

- Check every repository is clean on `main` and current with `origin/main`.
  Review the diff since the last published tag, the version, the changelog
  and HexDocs `source_ref`. Confirm the Hex account with `mix hex.user whoami`.
  A successful identity check alone does not prove write access.
- Recheck the package and release endpoints on Hex. The new Grok package can
  return 404 before its first release. If any candidate is already on Hex,
  reconcile its checksum, source commit, docs and tags before continuing.
- From CLI Subprocess Core, run
  `./scripts/prepared_release_graph_ci.sh --workspace-root "$(cd .. && pwd)"`.
  It checks both the workspace and the unpacked archives. Its path overrides
  cannot prove that the Hex requirements resolve together.
- Record the starting commit for each repo. Never upload a package with an
  unpublished required dependency. Never commit checksums from a rehearsal.

## Resolve the actual Hex dependency graph

Local development automatically uses sibling checkouts. Use a disposable
standalone copy of each **package directory** outside the workspace for the
release checks. Even a full clone of the Execution Plane repo contains
sibling components. Run the following from the chosen package directory.
Keep the parent toolchain in effect if the package inherits one.

```bash
set -euo pipefail
test "$(git branch --show-current)" = main
test -z "$(git status --porcelain)"
test "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)"
package_dir=$PWD
stage=$(mktemp -d)
staged_sha=$(git rev-parse HEAD)
prefix=$(git rev-parse --show-prefix)
tree=$staged_sha
if [ -n "$prefix" ]; then
  tree="$staged_sha:${prefix%/}"
fi
git -C "$(git rev-parse --show-toplevel)" archive "$tree" | tar -x -C "$stage"
(
  cd "$stage"
  mix deps.get
  mix deps
  mix deps.tree
)
diff -u mix.lock "$stage/mix.lock" || test "$?" -eq 1
```

Use the normal public Hex registry. Check the resolved versions below and
verify there are no path or Git sources. If necessary, run
`mix deps.update` with the specific lower packages inside the stage. Review
the lock diff, copy the verified lock back, commit just the intended changes
on `main`, and push. Recreate the stage from that exact commit before the
final proof. An unchanged lock needs no commit.

- Process, JSON-RPC and HTTP each require Execution Plane 0.3.5.
- CLI Subprocess Core requires Execution Plane 0.3.5, Process 0.3.6 and
  JSON-RPC 0.2.5. HTTP is independent of CLI Subprocess Core.
- All five SDKs and ASM require CLI Subprocess Core 0.12.0. Refresh their
  transitive locks too. ASM discovers SDKs at runtime. The older Codex,
  Antigravity and Amp releases require incompatible Core versions.
- After publishing Claude SDK 0.21.4, refresh the six standalone example
  locks against Hex using copies of each example project outside the SDK
  tree. Commit the example-only updates separately. Keep the release tag
  on the commit actually published.
- Inference has no hard dependency on ASM. Its example consumers use the
  updated SDKs and ASM. Publish from `apps/inference`.
- Prompt Runner requires ASM 0.18.0, CLI Subprocess Core 0.12.0 and
  Execution Plane Process 0.3.6. Refresh all three as a group.

## Check and publish one package at a time

Run the repo gates in the normal checkout, including `mix ci` where defined.
The Execution Plane root also runs Blitz across eight projects. In the
isolated standalone stage, run the applicable package gates. Prompt Runner
has no `mix ci` alias. Use its individual checks. Inference runs Dialyzer
in the test environment. Claude and Codex require separate Dialyzer runs.
For the standalone publication proof, run at least the following.

```bash
cd "$stage"
mix deps.get --check-locked
mix compile --warnings-as-errors
mix test
mix docs --warnings-as-errors
mix hex.build --output "$stage/package.tar"
tar -xOf "$stage/package.tar" metadata.config
mix hex.publish --dry-run --yes
cmp mix.lock "$package_dir/mix.lock"
```

Confirm the package name, version, files, Hex requirements and links.
Verify the checkout is still clean and matches the staged commit. Record
its full SHA as `published_sha`. On authorization, publish the package
and documentation together from the verified stage.

```bash
published_sha=$staged_sha
test "$(git -C "$package_dir" rev-parse HEAD)" = "$published_sha"
test -z "$(git -C "$package_dir" status --porcelain)"
mix hex.publish --yes
```

Verify the release at `https://hex.pm/api/packages/NAME/releases/VERSION`
and the docs at `https://hexdocs.pm/NAME/VERSION/`. Check the release
checksum against the archive actually uploaded, the requirements, the
changelog and the expected source reference. If upload status is unclear,
query Hex before retrying. If only docs failed, recover the docs separately.

## Tag and push the verified commit

Set `tag` to the single tag for this package from the table. Use a plain
lightweight tag. Confirm that the remote and local tag are absent first.

```bash
cd "$package_dir"
test "$(git branch --show-current)" = main
test "$(git rev-parse HEAD)" = "$published_sha"
test -z "$(git status --porcelain)"
test -z "$(git tag --list "$tag")"
remote_tag=$(git ls-remote origin "refs/tags/$tag")
test -z "$remote_tag"
git -c tag.gpgSign=false tag "$tag" "$published_sha"
git push origin main "refs/tags/$tag"
test "$(git cat-file -t "$tag")" = commit
test "$(git ls-remote origin "refs/tags/$tag" | cut -f1)" = "$published_sha"
```

Verify the HexDocs source links now resolve. Wait for the new version to
resolve from public Hex before staging the next dependent package. At the
end, check all 13 public releases, versioned docs and remote tag targets.
Compile a fresh consumer with all five SDKs, ASM, Inference and Prompt
Runner using ordinary Hex requirements and no overrides. Confirm every
branch tip is pushed, including post-release example lock commits.
