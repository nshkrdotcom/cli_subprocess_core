defmodule CliSubprocessCore.SessionTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias CliSubprocessCore.Payload
  alias CliSubprocessCore.ProviderProfiles.{Amp, Antigravity, Claude, Codex, Grok}
  alias CliSubprocessCore.Session

  @session_event_tag :cli_subprocess_core_session

  test "dedicated attempts reject nonlocal transport before launch" do
    {:ok, h} = CliSubprocessCore.Attempt.open()

    assert {:error, :unsupported_attempt_surface} =
             Session.start_session(
               attempt: h,
               provider: :grok,
               prompt: "offline",
               command: "/bin/false",
               execution_surface: [
                 surface_kind: :ssh_exec,
                 transport_options: [destination: "example.invalid"]
               ]
             )

    assert {:ok, %{decision: :failed, cleanup: %{status: :partial}}} =
             CliSubprocessCore.Attempt.await(h, 1000)
  end

  describe "first-party provider sessions" do
    test "Claude session emits normalized events from the built-in profile" do
      assert_fixture_session(:claude, Claude, "claude", "solve this", 10)
    end

    test "Codex session emits normalized events from the built-in profile" do
      assert_fixture_session(:codex, Codex, "codex", "review this", 7)
    end

    test "Amp session emits normalized events from the built-in profile" do
      assert_fixture_session(:amp, Amp, "amp", "ship it", 9)
    end

    test "Grok session emits normalized events from the built-in profile" do
      assert_fixture_session(:grok, Grok, "grok", "ship grok", 10)
    end

    test "Antigravity session emits normalized events from the built-in profile" do
      assert_fixture_session(:antigravity, Antigravity, "antigravity", "ship antigravity", 4, nil)
    end
  end

  test "large Codex prompt is delivered through stdin instead of argv" do
    prompt = String.duplicate("x", 73_741) <> "\n"

    script =
      create_test_script("""
      for arg in "$@"; do last="$arg"; done
      [ "$last" = "-" ]
      IFS= read -r line
      [ "${#line}" -eq 73741 ]
      printf '{"type":"result","stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}}\\n'
      """)

    ref = make_ref()

    assert {:ok, session, _info} =
             Session.start_session(
               provider: :codex,
               prompt: prompt,
               command: script,
               subscriber: {self(), ref}
             )

    assert_receive {@session_event_tag, ^ref, {:event, started}}, 2_000
    assert started.kind == :run_started
    assert_receive {@session_event_tag, ^ref, {:event, result}}, 5_000
    assert result.kind == :result
    assert :ok = Session.close(session)
  end

  test "subscribe, unsubscribe, send, and end_input drive the session transport" do
    gate_path = temp_path!("session_result_gate")

    script =
      create_test_script("""
      while IFS= read -r line; do
        printf '{"type":"assistant_delta","delta":"%s","session_id":"stdin-session"}\\n' "$line"
      done
      while [ ! -f "#{gate_path}" ]; do
        sleep 0.01
      done
      printf '{"type":"result","stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}}\\n'
      """)

    assert {:ok, session, _info} =
             Session.start_session(
               provider: :claude,
               prompt: "ignored",
               command: script,
               startup_mode: :lazy
             )

    {:links, links} = Process.info(self(), :links)
    refute session in links

    ref = make_ref()

    info = Session.info(session)
    assert is_map(info.transport.info)
    assert info.transport.status == :connected
    refute Map.has_key?(info.transport, :pid)
    refute Map.has_key?(info.transport, :subprocess_pid)
    refute Map.has_key?(info.transport, :os_pid)
    refute Map.has_key?(info.transport.info, :pid)
    refute Map.has_key?(info.transport.info, :os_pid)
    assert info.transport.stdout_mode == :line
    assert info.transport.stdin_mode == :line
    assert info.transport.pty? == false
    assert info.transport.interrupt_mode == :signal
    assert info.delivery.legacy_message == :session_event
    assert info.delivery.tagged_event_tag == @session_event_tag
    assert info.delivery.tagged_payload == :event
    assert info.transport.delivery.tagged_event_tag == :cli_subprocess_core_session_transport

    assert :ok = Session.subscribe(session, self(), ref)
    assert :ok = Session.send(session, "hello")
    assert :ok = Session.end_input(session)

    assert_receive {@session_event_tag, ^ref, {:event, delta}}, 2_000
    assert delta.kind == :assistant_delta
    assert delta.provider_session_id == "stdin-session"
    assert %Payload.AssistantDelta{content: "hello"} = delta.payload

    assert :ok = Session.unsubscribe(session, self())
    File.write!(gate_path, "release")

    monitor = Process.monitor(session)
    assert_receive {:DOWN, ^monitor, :process, ^session, :normal}, 2_000
    refute_receive {@session_event_tag, ^ref, {:event, _event}}, 0
  end

  test "start_link_session returns linked startup info through a public API" do
    script = create_test_script("sleep 60")

    assert {:ok, session, info} =
             Session.start_link_session(
               provider: :claude,
               prompt: "linked start",
               command: script
             )

    {:links, links} = Process.info(self(), :links)
    assert session in links
    assert info.delivery.tagged_event_tag == @session_event_tag
    assert info.transport.delivery.tagged_event_tag == :cli_subprocess_core_session_transport
    assert Session.delivery_info(session).tagged_event_tag == @session_event_tag

    monitor = Process.monitor(session)
    assert :ok = Session.close(session)
    assert_receive {:DOWN, ^monitor, :process, ^session, :normal}, 2_000
  end

  test "session startup carries generic execution metadata and transport tuning through the core" do
    script = create_test_script("sleep 60")

    assert {:ok, session, info} =
             Session.start_session(
               provider: :claude,
               prompt: "surface metadata",
               command: script,
               execution_surface: [
                 target_id: "target-1",
                 lease_ref: "lease-1",
                 surface_ref: "surface-1",
                 boundary_class: :local,
                 observability: %{suite: :phase_b}
               ],
               headless_timeout_ms: 321,
               startup_mode: :lazy
             )

    assert is_map(info.transport.info)
    assert info.transport.info.surface_kind == :local_subprocess
    assert info.transport.info.target_id == "target-1"
    assert info.transport.info.lease_ref == "lease-1"
    assert info.transport.info.surface_ref == "surface-1"
    assert info.transport.info.boundary_class == :local
    assert info.transport.info.observability == %{suite: :phase_b}

    %{transport_pid: transport_pid} = :sys.get_state(session)
    assert %{headless_timeout_ms: 321} = :sys.get_state(transport_pid)

    assert :ok = Session.close(session)
  end

  test "session startup forwards public buffer-limit aliases to the bounded transport" do
    script = create_test_script("sleep 60")

    assert {:ok, session, _info} =
             Session.start_session(
               provider: :claude,
               prompt: "buffer aliases",
               command: script,
               max_stdout_buffer_bytes: 2_048,
               max_stderr_buffer_bytes: 512,
               startup_mode: :lazy
             )

    %{transport_pid: transport_pid} = :sys.get_state(session)
    transport_state = :sys.get_state(transport_pid)
    assert transport_state.max_buffer_size == 2_048
    assert transport_state.max_stderr_buffer_size == 512

    assert :ok = Session.close(session)
  end

  test "oversize partial stdout is normalized as a transport error event" do
    ref = make_ref()
    long_fragment = String.duplicate("x", 128)
    script = create_test_script("printf '#{long_fragment}'; sleep 1")

    assert {:ok, session, _info} =
             Session.start_session(
               provider: :claude,
               prompt: "overflow",
               command: script,
               subscriber: {self(), ref},
               max_stdout_buffer_bytes: 16,
               oversize_line_chunk_bytes: 8,
               max_recoverable_line_bytes: 32,
               oversize_line_mode: :chunk_then_fail,
               buffer_overflow_mode: :fatal,
               startup_mode: :lazy
             )

    assert_receive {@session_event_tag, ^ref, {:event, run_started}}, 2_000
    assert run_started.kind == :run_started

    error_event = receive_session_event(ref, 5_000, &(&1.kind == :error))
    assert %Payload.Error{code: "transport_error", message: message} = error_event.payload
    assert message =~ "buffer"

    monitor = Process.monitor(session)
    assert_receive {:DOWN, ^monitor, :process, ^session, :normal}, 5_000
  end

  test "provider transport tuning stays top-level when the execution surface is canonical" do
    test_pid = self()
    stdin_path = temp_path!("amp_session_stdin")
    ref = make_ref()

    script =
      create_test_script("""
      cat > "#{stdin_path}"
      printf 'ERR_LINE\\n' >&2
      printf '{"type":"result","result":"ok"}\\n'
      """)

    assert {:ok, session, _info} =
             Session.start_session(
               provider: :amp,
               prompt: "ship it",
               command: script,
               subscriber: {self(), ref},
               stderr_callback: fn line -> send(test_pid, {:stderr_line, line}) end
             )

    assert_receive {:stderr_line, "ERR_LINE"}, 2_000
    assert_receive {@session_event_tag, ^ref, {:event, run_started}}, 2_000
    assert run_started.kind == :run_started
    result_event = receive_session_event(ref, 2_000, &(&1.kind == :result))
    assert result_event.kind == :result

    monitor = Process.monitor(session)
    assert_receive {:DOWN, ^monitor, :process, ^session, :normal}, 2_000
    assert File.read!(stdin_path) == ""
  end

  test "session startup forwards initial stdin payloads to the transport" do
    stdin_path = temp_path!("startup_session_stdin")
    ref = make_ref()

    script =
      create_test_script("""
      cat > "#{stdin_path}"
      printf '{"type":"result","result":"ok"}\\n'
      """)

    assert {:ok, session, _info} =
             Session.start_session(
               provider: :amp,
               prompt: "ship it",
               command: script,
               subscriber: {self(), ref},
               stdin: "payload-without-newline"
             )

    assert_receive {@session_event_tag, ^ref, {:event, run_started}}, 2_000
    assert run_started.kind == :run_started
    result_event = receive_session_event(ref, 2_000, &(&1.kind == :result))
    assert result_event.kind == :result

    monitor = Process.monitor(session)
    assert_receive {:DOWN, ^monitor, :process, ^session, :normal}, 2_000
    assert File.read!(stdin_path) == "payload-without-newline\n"
  end

  test "interrupt requests propagate through the session and surface a terminal error" do
    ref = make_ref()

    script =
      create_test_script("""
      trap 'exit 130' INT
      printf 'ready\\n' >&2
      sleep 60
      """)

    assert {:ok, session, _info} =
             Session.start_session(
               provider: :claude,
               prompt: "interrupt me",
               command: script,
               subscriber: {self(), ref}
             )

    assert_receive {@session_event_tag, ^ref, {:event, run_started}}, 2_000
    assert run_started.kind == :run_started

    assert_receive {@session_event_tag, ^ref, {:event, stderr_event}}, 2_000
    assert stderr_event.kind == :stderr
    assert %Payload.Stderr{content: "ready"} = stderr_event.payload

    assert :ok = Session.interrupt(session)

    assert_receive {@session_event_tag, ^ref, {:event, error_event}}, 5_000
    assert error_event.kind == :error
    assert %Payload.Error{message: message} = error_event.payload
    assert message =~ "CLI exited with code"

    runtime_failure =
      error_event.payload.metadata[:runtime_failure] ||
        error_event.payload.metadata["runtime_failure"]

    recovery = runtime_failure[:recovery] || runtime_failure["recovery"]

    assert recovery["class"] ==
             "provider_runtime_claim"

    assert recovery["retryable?"] == true

    monitor = Process.monitor(session)
    assert_receive {:DOWN, ^monitor, :process, ^session, reason}, 5_000
    assert reason in [:normal, :noproc]
  end

  test "stderr-only provider output is normalized before the terminal error" do
    ref = make_ref()

    script =
      create_test_script("""
      printf 'stderr-only chunk' >&2
      exit 42
      """)

    assert {:ok, session, _info} =
             Session.start_session(
               provider: :claude,
               prompt: "stderr only",
               command: script,
               subscriber: {self(), ref}
             )

    assert_receive {@session_event_tag, ^ref, {:event, run_started}}, 2_000
    assert run_started.kind == :run_started

    assert_receive {@session_event_tag, ^ref, {:event, stderr_event}}, 2_000
    assert stderr_event.kind == :stderr
    assert %Payload.Stderr{content: "stderr-only chunk"} = stderr_event.payload

    assert_receive {@session_event_tag, ^ref, {:event, error_event}}, 2_000
    assert error_event.kind == :error
    assert %Payload.Error{message: message} = error_event.payload
    assert message =~ "CLI exited with code 42"

    runtime_failure =
      error_event.payload.metadata[:runtime_failure] ||
        error_event.payload.metadata["runtime_failure"]

    recovery = runtime_failure[:recovery] || runtime_failure["recovery"]

    assert recovery["class"] ==
             "provider_runtime_claim"

    assert recovery["retryable?"] == true

    monitor = Process.monitor(session)
    assert_receive {:DOWN, ^monitor, :process, ^session, reason}, 2_000
    assert reason in [:normal, :noproc]
  end

  test "subscriber churn reuses the existing monitor for the same pid" do
    script = create_test_script("sleep 60")

    assert {:ok, session, _info} =
             Session.start_session(
               provider: :claude,
               prompt: "hold",
               command: script
             )

    first_ref = make_ref()
    second_ref = make_ref()

    assert :ok = Session.subscribe(session, self(), first_ref)
    assert {:monitors, monitors_after_first_subscribe} = Process.info(session, :monitors)
    assert length(monitors_after_first_subscribe) == 1

    assert :ok = Session.subscribe(session, self(), second_ref)
    assert {:monitors, monitors_after_second_subscribe} = Process.info(session, :monitors)
    assert length(monitors_after_second_subscribe) == 1

    state = :sys.get_state(session)
    assert %{tag: ^second_ref} = state.subscribers[self()]

    assert :ok = Session.unsubscribe(session, self())
    assert {:monitors, []} = Process.info(session, :monitors)

    assert :ok = Session.close(session)
  end

  test "lazy transport startup errors return before the session reports run_started" do
    missing_cwd =
      Path.join(
        System.tmp_dir!(),
        "cli_subprocess_core_session_missing_#{System.unique_integer([:positive])}"
      )

    ref = make_ref()
    script = create_test_script("printf 'never-runs\\n'")

    assert capture_log(fn ->
             assert {:error,
                     {:transport,
                      %ExecutionPlane.Process.Transport.Error{
                        reason: {:cwd_not_found, ^missing_cwd}
                      }}} =
                      Session.start_session(
                        provider: :claude,
                        prompt: "missing cwd",
                        command: script,
                        cwd: missing_cwd,
                        startup_mode: :lazy,
                        subscriber: {self(), ref}
                      )
           end) == ""

    refute_receive {@session_event_tag, ^ref, {:event, _event}}, 0
  end

  test "extract_event unwraps tagged session delivery without depending on the outer atom" do
    ref = make_ref()
    script = create_test_script(~s|printf '{"type":"result"}\n'|)

    assert {:ok, session, info} =
             Session.start_session(
               provider: :claude,
               prompt: "custom tag",
               command: script,
               subscriber: {self(), ref},
               session_event_tag: :custom_runtime_session
             )

    assert info.delivery.tagged_event_tag == :custom_runtime_session
    assert Session.delivery_info(session).tagged_event_tag == :custom_runtime_session

    assert_receive message, 2_000
    assert {:ok, run_started} = Session.extract_event(message, ref)
    assert run_started.kind == :run_started

    assert_receive message, 2_000
    assert {:ok, result_event} = Session.extract_event(message, ref)
    assert result_event.kind == :result

    monitor = Process.monitor(session)
    assert_receive {:DOWN, ^monitor, :process, ^session, :normal}, 2_000
  end

  test "extract_event unwraps legacy session delivery" do
    event = CliSubprocessCore.Event.new(:run_started)

    assert {:ok, ^event} = Session.extract_event({:session_event, event})
    assert :error = Session.extract_event({:unexpected, event})
  end

  defp assert_fixture_session(
         provider,
         profile,
         fixture_name,
         prompt,
         expected_event_count,
         expected_provider_session_id \\ :provider_default
       ) do
    ref = make_ref()
    fixture_path = fixture_path(fixture_name)
    script = create_fixture_cli(fixture_path)

    assert {:ok, session, info} =
             Session.start_session(
               provider: provider,
               prompt: prompt,
               command: script,
               subscriber: {self(), ref},
               metadata: %{lane: :core}
             )

    # The fixture can emit all frames and exit before the later event
    # assertions finish. Monitor immediately so a normal exit is not observed
    # as `:noproc` after the fact.
    monitor = Process.monitor(session)

    assert info.provider == provider
    assert info.profile == profile
    assert info.invocation.command == script
    assert info.transport.status == :connected

    events = receive_session_events(ref, expected_event_count)

    assert Enum.map(events, & &1.sequence) == Enum.to_list(1..expected_event_count)
    assert Enum.all?(events, &(&1.provider == provider))

    [run_started | parsed_events] = events
    assert run_started.kind == :run_started
    assert %Payload.RunStarted{command: ^script} = run_started.payload
    assert run_started.metadata == %{lane: :core}

    assert Enum.any?(parsed_events, &(&1.kind == :result))

    expected_provider_session_id =
      case expected_provider_session_id do
        :provider_default -> "#{provider}-session-1"
        value -> value
      end

    assert Enum.at(parsed_events, 0).provider_session_id == expected_provider_session_id

    assert_receive {:DOWN, ^monitor, :process, ^session, :normal}, 2_000
  end

  defp receive_session_events(ref, count) when is_integer(count) and count > 0 do
    Enum.map(1..count, fn _index ->
      assert_receive {@session_event_tag, ^ref, {:event, event}}, 2_000
      event
    end)
  end

  defp create_fixture_cli(fixture_path) do
    create_test_script("""
    cat "#{fixture_path}"
    """)
  end

  defp fixture_path(fixture_name) do
    Path.expand("../fixtures/provider_profiles/#{fixture_name}.jsonl", __DIR__)
  end

  defp create_test_script(body) do
    dir =
      Path.join(
        System.tmp_dir!(),
        "cli_subprocess_core_session_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)

    path = Path.join(dir, "fixture.sh")

    File.write!(path, """
    #!/usr/bin/env bash
    set -euo pipefail
    #{body}
    """)

    File.chmod!(path, 0o755)

    on_exit(fn ->
      File.rm_rf!(dir)
    end)

    path
  end

  defp temp_path!(name) do
    dir =
      Path.join(
        System.tmp_dir!(),
        "cli_subprocess_core_session_tmp_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)

    on_exit(fn ->
      File.rm_rf!(dir)
    end)

    Path.join(dir, name)
  end

  defp receive_session_event(ref, timeout_ms, predicate) when is_reference(ref) do
    deadline_ms = System.monotonic_time(:millisecond) + timeout_ms
    do_receive_session_event(ref, deadline_ms, predicate)
  end

  defp do_receive_session_event(ref, deadline_ms, predicate) when is_reference(ref) do
    remaining_ms = max(deadline_ms - System.monotonic_time(:millisecond), 0)

    receive do
      {@session_event_tag, ^ref, {:event, event}} ->
        if predicate.(event) do
          event
        else
          do_receive_session_event(ref, deadline_ms, predicate)
        end
    after
      remaining_ms ->
        flunk("timed out waiting for matching session event")
    end
  end
end
