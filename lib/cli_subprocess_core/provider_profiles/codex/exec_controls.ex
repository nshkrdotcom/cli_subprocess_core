defmodule CliSubprocessCore.ProviderProfiles.Codex.ExecControls do
  @moduledoc "Local Codex conversation options shared by the Core and SDK Exec profiles."

  @choices [
    strict_config: [true, false],
    model_reasoning_summary: ~w(auto concise detailed none),
    model_verbosity: ~w(low medium high),
    read_memories: [true, false],
    subagents: [true, false],
    worktree: [true, false],
    service_tier: :nonempty,
    web_search_mode: ~w(disabled cached indexed live),
    approvals_reviewer: ~w(user auto-review auto_review)
  ]

  def validate(opts, mode) do
    Enum.reduce_while(@choices, :ok, fn {key, choices}, :ok ->
      value = Keyword.get(opts, key)

      if is_nil(value) or (valid?(value, choices) and allowed?(key, mode)) do
        {:cont, :ok}
      else
        {:halt, {:error, {:invalid_option, key}}}
      end
    end)
  end

  defp valid?(v, :nonempty) when is_binary(v),
    do:
      String.trim(v) != "" and not String.starts_with?(v, "-") and not String.contains?(v, <<0>>)

  defp valid?(_, :nonempty), do: false

  defp valid?(v, choices) when is_binary(v) or is_atom(v),
    do: v in choices or to_string(v) in choices

  defp valid?(_, _), do: false

  defp allowed?(_, mode) when mode in [:remote, :restricted], do: false
  defp allowed?(:read_memories, mode), do: mode in [:fresh, :review]
  defp allowed?(:subagents, mode), do: mode == :fresh
  defp allowed?(:worktree, mode), do: mode in [:fresh, :fork]
  defp allowed?(:service_tier, mode), do: mode != :resume
  defp allowed?(_, _), do: true

  def args(opts) do
    pair("--verbosity", opts[:model_verbosity]) ++
      pair("--reasoning-summary", opts[:model_reasoning_summary]) ++
      if(opts[:strict_config], do: ["--strict-config"], else: []) ++
      preference("read-memories", opts[:read_memories]) ++
      preference("subagents", opts[:subagents]) ++
      if(opts[:worktree], do: ["--worktree"], else: []) ++
      pair("--service-tier", opts[:service_tier]) ++
      pair("--web-search", opts[:web_search_mode]) ++
      pair("--approvals-reviewer", opts[:approvals_reviewer])
  end

  defp preference(_, nil), do: []
  defp preference(flag, true), do: ["--" <> flag]
  defp preference(flag, false), do: ["--no-" <> flag]
  defp pair(_, nil), do: []

  defp pair("--approvals-reviewer" = flag, v) when v in [:auto_review, "auto_review"],
    do: [flag, "auto-review"]

  defp pair(flag, v), do: [flag, to_string(v)]
end
