defmodule CliSubprocessCore.CodexControlsTest do
  use ExUnit.Case, async: true
  alias CliSubprocessCore.ProviderProfiles.Codex

  test "local controls retain false and keep switch-like prompts positional" do
    assert {:ok, cmd} =
             Codex.build_invocation(
               command: "/bin/echo",
               prompt: "--version",
               read_memories: false,
               strict_config: true,
               model_verbosity: :low,
               model_reasoning_summary: :concise,
               subagents: false,
               service_tier: "flex",
               web_search_mode: :indexed,
               approvals_reviewer: :auto_review,
               worktree: true
             )

    for flag <-
          ~w(--no-read-memories --no-subagents --service-tier flex --web-search indexed --approvals-reviewer auto-review --worktree),
        do: assert(flag in cmd.args)

    for flag <- ~w(--verbosity low --reasoning-summary concise --strict-config),
        do: assert(flag in cmd.args)

    assert Enum.take(cmd.args, -2) == ["--", "--version"]
  end

  test "incompatible controls fail before launch" do
    for opts <- [
          [resume: "abc", read_memories: true],
          [resume: "abc", service_tier: "fast"],
          [resume: "abc", subagents: false],
          [read_memories: :invalid],
          [completion_only: true, web_search_mode: :live]
        ] do
      assert {:error, _} = Codex.build_invocation([prompt: "test", command: "/bin/echo"] ++ opts)
    end
  end
end
