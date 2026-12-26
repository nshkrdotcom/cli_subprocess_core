defmodule CliSubprocessCore.Attempt do
  @moduledoc """
  Independent settlement for one private CLI transport. Pass an open handle
  as `:attempt` when starting the session. Await is passive. A clean receipt
  proves transport closure only. Handles expire 30 seconds after settlement.
  """
  alias ExecutionPlane.Process.Attempt, as: Owner

  def open(opts \\ []) do
    with {:ok, _} <- Application.ensure_all_started(:cli_subprocess_core), do: Owner.open(opts)
  end

  defdelegate cancel(handle, reason \\ :user_requested, timeout \\ 5000), to: Owner
  defdelegate await(handle, timeout \\ 5000), to: Owner
  defdelegate close(handle, reason \\ :user_requested, timeout \\ 5000), to: Owner

  @doc false
  def claim(nil), do: :ok
  def claim(h), do: Owner.claim(h)

  @doc false
  def flush(nil), do: :ok

  def flush(%{attempt_id: id}) do
    receive do
      {:cli_attempt_stopped, ^id} -> :ok
    after
      0 -> :ok
    end
  end

  @doc false
  def finish(nil, _), do: :ok
  def finish(handle, decision), do: Owner.finish(handle, decision)

  @doc "Start an exclusively owned session and return its independent attempt handle."
  def start(runtime, opts, control \\ []) do
    with {:ok, h} <- open(control) do
      start_session(runtime, opts, h)
    end
  end

  defp start_session(runtime, opts, h) do
    case runtime.start_session(Keyword.put(opts, :attempt, h)) do
      {:ok, pid, info} ->
        {:ok, pid, info, h}

      error ->
        finish(h, :failed)
        error
    end
  catch
    kind, reason ->
      finish(h, :failed)
      :erlang.raise(kind, reason, __STACKTRACE__)
  end
end
