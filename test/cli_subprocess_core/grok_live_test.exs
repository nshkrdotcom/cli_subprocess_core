defmodule CliSubprocessCore.GrokLiveTest do
  use ExUnit.Case, async: false

  alias CliSubprocessCore.Payload
  alias CliSubprocessCore.Session

  @moduletag :live
  @moduletag :grok

  test "real Grok CLI emits stream-json through the built-in profile" do
    tmp_dir =
      Path.join(
        System.tmp_dir!(),
        "cli_subprocess_core_grok_live_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(tmp_dir)

    on_exit(fn -> File.rm_rf(tmp_dir) end)

    ref = make_ref()

    assert {:ok, session, info} =
             Session.start_session(
               provider: :grok,
               prompt: "Reply with exactly: GROK_OK and do not edit files.",
               cwd: tmp_dir,
               permission_mode: :bypass,
               subscriber: {self(), ref},
               headless_timeout_ms: 120_000
             )

    assert info.provider == :grok

    events = collect_until_result(ref, [], System.monotonic_time(:millisecond) + 120_000)
    assert Enum.any?(events, &(&1.kind == :assistant_delta or &1.kind == :assistant_message))

    assert Enum.any?(events, fn
             %{kind: :result, payload: %Payload.Result{output: %{result: result}}}
             when is_binary(result) ->
               String.contains?(result, "GROK_OK")

             _event ->
               false
           end)

    assert :ok = Session.close(session)
  end

  test "real Grok CLI emits a tool-call stream through the built-in profile" do
    tmp_dir =
      Path.join(
        System.tmp_dir!(),
        "cli_subprocess_core_grok_live_tool_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(tmp_dir)
    on_exit(fn -> File.rm_rf(tmp_dir) end)

    ref = make_ref()

    assert {:ok, session, info} =
             Session.start_session(
               provider: :grok,
               prompt: "Run the shell command: echo GROK_TOOL_OK. Do not edit files.",
               cwd: tmp_dir,
               permission_mode: :bypass,
               subscriber: {self(), ref},
               headless_timeout_ms: 120_000
             )

    assert info.provider == :grok

    events = collect_until_result(ref, [], System.monotonic_time(:millisecond) + 120_000)

    assert Enum.any?(events, &(&1.kind == :tool_use))
    assert Enum.any?(events, &(&1.kind == :tool_result))

    assert Enum.any?(events, fn
             %{kind: :tool_result, payload: %Payload.ToolResult{content: content}}
             when is_binary(content) ->
               String.contains?(content, "GROK_TOOL_OK")

             _event ->
               false
           end)

    assert :ok = Session.close(session)
  end

  test "real Grok CLI honors headless tool allowlists and max turns" do
    tmp_dir =
      Path.join(
        System.tmp_dir!(),
        "cli_subprocess_core_grok_live_tools_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(tmp_dir)
    on_exit(fn -> File.rm_rf(tmp_dir) end)

    ref = make_ref()

    assert {:ok, session, info} =
             Session.start_session(
               provider: :grok,
               prompt: "Reply with exactly: GROK_TOOLS_OK. Do not edit files.",
               cwd: tmp_dir,
               permission_mode: :bypass,
               tools: ["read_file", "grep", "list_dir"],
               disallowed_tools: ["web_search"],
               max_turns: 2,
               subscriber: {self(), ref},
               headless_timeout_ms: 120_000
             )

    assert info.provider == :grok

    events = collect_until_result(ref, [], System.monotonic_time(:millisecond) + 120_000)

    assert Enum.any?(events, fn
             %{kind: :result, payload: %Payload.Result{output: %{result: result}}}
             when is_binary(result) ->
               String.contains?(result, "GROK_TOOLS_OK")

             _event ->
               false
           end)

    assert :ok = Session.close(session)
  end

  test "real Grok CLI resumes a session by id" do
    tmp_dir =
      Path.join(
        System.tmp_dir!(),
        "cli_subprocess_core_grok_live_resume_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(tmp_dir)
    on_exit(fn -> File.rm_rf(tmp_dir) end)

    first_ref = make_ref()

    assert {:ok, first_session, first_info} =
             Session.start_session(
               provider: :grok,
               prompt: "Remember the token GROK_RESUME_TOKEN. Reply with exactly: FIRST_OK",
               cwd: tmp_dir,
               permission_mode: :bypass,
               max_turns: 1,
               subscriber: {self(), first_ref},
               headless_timeout_ms: 120_000
             )

    first_events =
      collect_until_result(first_ref, [], System.monotonic_time(:millisecond) + 120_000)

    session_id =
      first_info[:provider_session_id] ||
        Enum.find_value(first_events, & &1.provider_session_id)

    assert is_binary(session_id) and session_id != ""
    assert :ok = Session.close(first_session)

    resume_ref = make_ref()

    assert {:ok, resume_session, _resume_info} =
             Session.start_session(
               provider: :grok,
               prompt: "What token did I ask you to remember? Reply with only that token.",
               cwd: tmp_dir,
               permission_mode: :bypass,
               resume: session_id,
               max_turns: 1,
               subscriber: {self(), resume_ref},
               headless_timeout_ms: 120_000
             )

    resume_events =
      collect_until_result(resume_ref, [], System.monotonic_time(:millisecond) + 120_000)

    assert Enum.any?(resume_events, fn
             %{kind: :result, payload: %Payload.Result{output: %{result: result}}}
             when is_binary(result) ->
               String.contains?(result, "GROK_RESUME_TOKEN")

             _event ->
               false
           end)

    assert :ok = Session.close(resume_session)
  end

  defp collect_until_result(ref, events, deadline_ms) do
    timeout = max(deadline_ms - System.monotonic_time(:millisecond), 0)

    receive do
      {_tag, ^ref, {:event, event}} ->
        next_events = events ++ [event]

        if event.kind == :result do
          next_events
        else
          collect_until_result(ref, next_events, deadline_ms)
        end
    after
      timeout ->
        flunk("timed out waiting for grok live result")
    end
  end
end
