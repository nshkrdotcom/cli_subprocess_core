defmodule CliSubprocessCore.Session do
  @moduledoc """
  Common CLI session runtime above the raw transport layer.
  """

  use GenServer

  import Kernel, except: [send: 2]

  alias CliSubprocessCore.{
    Command,
    Event,
    GovernedSecurity,
    Payload,
    ProviderProfile,
    ProviderRegistry,
    RecoveryEnvelope,
    Runtime,
    Session.Delivery,
    Session.Options,
    TransportInfo
  }

  alias ExecutionPlane.Process.Transport
  alias ExecutionPlane.Process.Transport.Error, as: RuntimeTransportError

  @session_start_timeout_ms 5_000
  @transport_event_tag :cli_subprocess_core_session_transport
  @transport_start_timeout_ms 5_000
  @transport_start_poll_ms 10
  @codex_argv_prompt_limit 32_768

  defstruct provider: nil,
            attempt: nil,
            profile: nil,
            invocation: nil,
            options: nil,
            runtime: nil,
            parser_state: nil,
            subscribers: %{},
            transport_pid: nil,
            transport_ref: nil,
            teardown: nil

  @type subscriber_info :: %{
          monitor_ref: reference(),
          tag: :legacy | reference()
        }

  @type t :: %__MODULE__{
          provider: atom(),
          profile: module(),
          invocation: CliSubprocessCore.Command.t(),
          options: Options.t(),
          runtime: Runtime.t(),
          parser_state: term(),
          subscribers: %{optional(pid()) => subscriber_info()},
          transport_pid: pid(),
          transport_ref: reference(),
          teardown: CliSubprocessCore.ProviderProfile.teardown() | nil
        }

  @doc """
  Starts a linked session process.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) when is_list(opts) do
    Application.ensure_all_started(:cli_subprocess_core)

    {genserver_opts, init_opts} = Keyword.split(opts, [:name])
    GenServer.start_link(__MODULE__, init_opts, genserver_opts)
  end

  @doc """
  Starts a linked session and returns the pid together with its initial info
  snapshot.
  """
  @spec start_link_session(keyword()) :: {:ok, pid(), map()} | {:error, term()}
  def start_link_session(opts) when is_list(opts) do
    with_trap_exit(fn -> start_with_info(:start_link, opts) end)
  end

  @doc """
  Starts a session and returns the pid together with its initial info snapshot.
  """
  @spec start_session(keyword()) :: {:ok, pid(), map()} | {:error, term()}
  def start_session(opts) when is_list(opts) do
    start_with_info(:start, opts)
  end

  @doc """
  Sends provider input through the underlying transport.
  """
  @spec send(pid(), iodata() | map() | list()) :: :ok | {:error, term()}
  def send(session, input) when is_pid(session) do
    GenServer.call(session, {:send, input})
  catch
    :exit, reason -> {:error, reason}
  end

  @doc """
  Alias for `send/2` that preserves the runtime-kit naming.
  """
  @spec send_input(pid(), iodata() | map() | list(), keyword()) :: :ok | {:error, term()}
  def send_input(session, input, _opts \\ []) when is_pid(session) do
    send(session, input)
  end

  @doc """
  Closes stdin for EOF-driven CLIs.
  """
  @spec end_input(pid()) :: :ok | {:error, term()}
  def end_input(session) when is_pid(session) do
    GenServer.call(session, :end_input)
  catch
    :exit, reason -> {:error, reason}
  end

  @doc """
  Sends an interrupt request to the underlying transport.
  """
  @spec interrupt(pid()) :: :ok | {:error, term()}
  def interrupt(session) when is_pid(session) do
    GenServer.call(session, :interrupt)
  catch
    :exit, reason -> {:error, reason}
  end

  @doc """
  Stops the session and closes the transport.
  """
  @spec close(pid()) :: :ok
  def close(session) when is_pid(session) do
    GenServer.stop(session, :normal)
  catch
    :exit, _reason -> :ok
  end

  @doc """
  Subscribes a process in legacy mode.
  """
  @spec subscribe(pid(), pid()) :: :ok | {:error, term()}
  def subscribe(session, pid) when is_pid(session) and is_pid(pid) do
    subscribe(session, pid, :legacy)
  end

  @doc """
  Subscribes a process with an explicit tag.
  """
  @spec subscribe(pid(), pid(), :legacy | reference()) :: :ok | {:error, term()}
  def subscribe(session, pid, tag)
      when is_pid(session) and is_pid(pid) and (tag == :legacy or is_reference(tag)) do
    GenServer.call(session, {:subscribe, pid, tag})
  catch
    :exit, reason -> {:error, reason}
  end

  @doc """
  Removes a subscriber.
  """
  @spec unsubscribe(pid(), pid()) :: :ok
  def unsubscribe(session, pid) when is_pid(session) and is_pid(pid) do
    GenServer.call(session, {:unsubscribe, pid})
  catch
    :exit, _reason -> :ok
  end

  @doc """
  Returns session runtime and transport information.
  """
  @spec info(pid()) :: map()
  def info(session) when is_pid(session) do
    GenServer.call(session, :info)
  catch
    :exit, _reason -> %{}
  end

  @doc """
  Extracts a normalized session event from a legacy mailbox message.

  Tagged subscribers should use `extract_event/2` so their code does not
  depend on a specific outer event atom.
  """
  @spec extract_event(term()) :: {:ok, Event.t()} | :error
  def extract_event({:session_event, %Event{} = event}), do: {:ok, event}
  def extract_event(_message), do: :error

  @doc """
  Extracts a normalized session event for a tagged subscriber reference.

  This is the stable core-owned way for adapters to consume session delivery
  without hard-coding the configured outer event atom.
  """
  @spec extract_event(term(), reference()) :: {:ok, Event.t()} | :error
  def extract_event({event_tag, ref, {:event, %Event{} = event}}, ref) when is_atom(event_tag) do
    {:ok, event}
  end

  def extract_event(message, _ref), do: extract_event(message)

  @doc """
  Returns stable mailbox-delivery metadata for the current session.
  """
  @spec delivery_info(pid()) :: Delivery.t() | nil
  def delivery_info(session) when is_pid(session) do
    case info(session) do
      %{delivery: %Delivery{} = delivery} -> delivery
      _other -> nil
    end
  end

  @impl GenServer
  def init(opts) do
    {attempt, opts} = Keyword.pop(opts, :attempt)

    with :ok <- reserve_attempt(attempt),
         {:ok, options} <- Options.new(opts),
         :ok <- validate_attempt_surface(attempt, options),
         {:ok, profile} <- resolve_profile(options),
         options = stage_large_codex_prompt(options, profile),
         provider_profile_options = Options.provider_profile_options(options),
         transport_profile_options = profile.transport_options(provider_profile_options),
         {:ok, invocation, teardown} <-
           ProviderProfile.normalize_build_result(
             profile.build_invocation(provider_profile_options)
           ),
         :ok <- validate_built_invocation(invocation, teardown),
         {:ok, transport_pid, transport_ref} <-
           start_transport(options, transport_profile_options, invocation, attempt) do
      state =
        %__MODULE__{
          attempt: attempt,
          provider: options.provider,
          profile: profile,
          invocation: invocation,
          options: options,
          runtime:
            Runtime.new(provider: options.provider, profile: profile, metadata: options.metadata),
          parser_state: profile.init_parser_state(provider_profile_options),
          subscribers: %{},
          transport_pid: transport_pid,
          transport_ref: transport_ref,
          teardown: teardown
        }
        |> maybe_put_subscriber(options.subscriber)

      case maybe_bootstrap_stdin(state, options.stdin, transport_profile_options) do
        :ok ->
          maybe_send_started(state)
          {:ok, state, {:continue, :emit_run_started}}

        {:error, reason} ->
          _ = Transport.close(state.transport_pid)
          {:stop, reason}
      end
    else
      :error ->
        {:stop, {:provider_not_found, Keyword.get(opts, :provider)}}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  # Codex exec accepts `-` as a stdin prompt. Keep large prompts off argv:
  # erlexec's port command fails before Codex starts when an argument grows
  # beyond its command buffer. Session already sends and closes bootstrap stdin.
  defp stage_large_codex_prompt(
         %Options{provider: :codex, stdin: nil, provider_options: provider_options} = options,
         CliSubprocessCore.ProviderProfiles.Codex
       ) do
    case Keyword.get(provider_options, :prompt) do
      prompt when is_binary(prompt) and byte_size(prompt) > @codex_argv_prompt_limit ->
        %Options{
          options
          | stdin: prompt,
            provider_options: Keyword.put(provider_options, :prompt, "-")
        }

      _ ->
        options
    end
  end

  defp stage_large_codex_prompt(options, _profile), do: options

  @impl GenServer
  def handle_continue(:emit_run_started, state) do
    payload =
      Payload.RunStarted.new(
        provider_session_id: state.runtime.provider_session_id,
        command: state.invocation.command,
        args: state.invocation.args,
        cwd: state.invocation.cwd
      )

    {event, runtime} = Runtime.next_event(state.runtime, :run_started, payload)
    dispatch_event(state, event)

    {:noreply, %{state | runtime: runtime}}
  end

  @impl GenServer
  def handle_call({:send, input}, _from, state) do
    {:reply, Transport.send(state.transport_pid, input), state}
  end

  def handle_call(:end_input, _from, state) do
    {:reply, Transport.end_input(state.transport_pid), state}
  end

  def handle_call(:interrupt, _from, %{attempt: h} = state) when not is_nil(h) do
    case CliSubprocessCore.Attempt.cancel(h) do
      {:ok, _} -> {:reply, :ok, state}
      error -> {:reply, error, state}
    end
  end

  def handle_call(:interrupt, _from, state) do
    {:reply, Transport.interrupt(state.transport_pid), state}
  end

  def handle_call({:subscribe, pid, tag}, _from, state) do
    {:reply, :ok, put_subscriber(state, pid, tag)}
  end

  def handle_call({:unsubscribe, pid}, _from, state) do
    {:reply, :ok, remove_subscriber(state, pid)}
  end

  def handle_call(:info, _from, state) do
    {:reply, session_info(state), state}
  end

  @impl GenServer
  def handle_info({@transport_event_tag, ref, {:message, line}}, %{transport_ref: ref} = state) do
    {events, parser_state} = state.profile.decode_stdout(line, state.parser_state)
    state = %{state | parser_state: parser_state}
    {:noreply, normalize_and_dispatch(state, events)}
  end

  def handle_info({@transport_event_tag, ref, {:stderr, chunk}}, %{transport_ref: ref} = state) do
    {events, parser_state} = state.profile.decode_stderr(chunk, state.parser_state)
    state = %{state | parser_state: parser_state}
    {:noreply, normalize_and_dispatch(state, events)}
  end

  def handle_info(
        {@transport_event_tag, ref, {:error, transport_error}},
        %{transport_ref: ref} = state
      ) do
    payload =
      Payload.Error.new(
        message: transport_error.message,
        code: "transport_error",
        metadata:
          transport_error.context
          |> Map.put(:recovery, RecoveryEnvelope.from_transport_error(transport_error))
      )

    {event, runtime} = Runtime.next_event(state.runtime, :error, payload, raw: transport_error)
    dispatch_event(state, event)

    {:noreply, %{state | runtime: runtime}}
  end

  def handle_info(
        {@transport_event_tag, ref, {:exit, process_exit}},
        %{transport_ref: ref} = state
      ) do
    {events, parser_state} = state.profile.handle_exit(process_exit, state.parser_state)
    state = %{state | parser_state: parser_state}
    state = normalize_and_dispatch(state, events)

    CliSubprocessCore.Attempt.finish(
      state.attempt,
      if(process_exit.code == 0, do: :completed, else: :failed)
    )

    {:stop, :normal, state}
  end

  def handle_info({:DOWN, monitor_ref, :process, pid, _reason}, state) do
    {:noreply, remove_subscriber_by_monitor(state, monitor_ref, pid)}
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl GenServer
  def terminate(reason, state) do
    CliSubprocessCore.Attempt.finish(
      state.attempt,
      if(reason == :normal, do: :cancelled, else: :failed)
    )

    if is_pid(state.transport_pid) do
      safe_close_transport(Transport, state.transport_pid)
    end

    # Covers a normal stop, an error stop, an interrupt, and an explicit close.
    # A brutally killed session never reaches here; `EphemeralFiles` monitors
    # this process and removes the same resources then.
    run_teardown(state)
  end

  defp run_teardown(%__MODULE__{teardown: teardown}) when is_function(teardown, 0) do
    teardown.()
    :ok
  end

  defp run_teardown(_state), do: :ok

  # A session that never starts its transport still materialized whatever the
  # profile created for it.
  defp validate_built_invocation(invocation, teardown) do
    case ProviderProfile.validate_invocation(invocation) do
      :ok ->
        :ok

      {:error, _reason} = error ->
        teardown.()
        error
    end
  end

  defp resolve_profile(%Options{profile: profile}) when is_atom(profile) and not is_nil(profile),
    do: {:ok, profile}

  defp resolve_profile(%Options{provider: provider, registry: registry}) do
    ProviderRegistry.fetch(provider, registry)
  catch
    :exit, reason -> {:error, reason}
  end

  defp start_with_info(start_fun, opts) when start_fun in [:start, :start_link] do
    Application.ensure_all_started(:cli_subprocess_core)

    ref = make_ref()

    {genserver_opts, init_opts} =
      Keyword.split(Keyword.put(opts, :starter, {self(), ref}), [:name])

    case apply(GenServer, start_fun, [__MODULE__, init_opts, genserver_opts]) do
      {:ok, pid} ->
        await_started_session(pid, ref)

      {:error, reason} ->
        {:error, normalize_transport_start_reason(reason)}
    end
  end

  defp await_started_session(pid, ref, timeout_ms \\ @session_start_timeout_ms) do
    receive do
      {:cli_subprocess_core_session_started, ^ref, info} ->
        {:ok, pid, info}

      {:EXIT, ^pid, reason} ->
        {:error, reason}
    after
      timeout_ms ->
        safe_stop_started_session(pid)
        {:error, :session_start_timeout}
    end
  end

  defp with_trap_exit(fun) when is_function(fun, 0) do
    previous_trap_exit? = Process.flag(:trap_exit, true)

    try do
      fun.()
    after
      Process.flag(:trap_exit, previous_trap_exit?)
    end
  end

  defp validate_attempt_surface(nil, _), do: :ok

  defp validate_attempt_surface(_, options) do
    case Options.execution_surface(options) do
      %{surface_kind: :local_subprocess} -> :ok
      _ -> {:error, :unsupported_attempt_surface}
    end
  end

  defp reserve_attempt(nil), do: :ok
  defp reserve_attempt(h), do: ExecutionPlane.Process.Attempt.reserve(h)
  defp bind_attempt(nil, _), do: :ok
  defp bind_attempt(h, pid), do: ExecutionPlane.Process.Attempt.bind(h, pid)

  defp start_transport(options, transport_profile_options, invocation, attempt) do
    transport_ref = make_ref()
    execution_surface = Options.execution_surface(options)

    transport_runtime_opts =
      transport_profile_options
      |> maybe_defer_close_stdin_on_start(options.stdin)
      |> Keyword.drop([
        :command,
        :args,
        :cwd,
        :env,
        :subscriber,
        :event_tag,
        :execution_surface,
        :surface_kind,
        :transport_options,
        :target_id,
        :lease_ref,
        :surface_ref,
        :boundary_class,
        :observability
      ])

    transport_opts =
      [
        command: invocation,
        subscriber: {self(), transport_ref},
        event_tag: @transport_event_tag,
        execution_surface: execution_surface,
        stdin: options.stdin
      ] ++ transport_runtime_opts

    case Transport.start(
           Keyword.put(
             transport_opts,
             :command,
             Command.to_runtime_command(invocation, Transport)
           )
         ) do
      {:ok, transport_pid} ->
        with :ok <- bind_attempt(attempt, transport_pid),
             :ok <- await_transport_started(Transport, transport_pid) do
          {:ok, transport_pid, transport_ref}
        else
          {:error, reason} ->
            safe_close_transport(Transport, transport_pid)
            {:error, reason}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp maybe_bootstrap_stdin(_state, nil, _transport_profile_options), do: :ok

  defp maybe_bootstrap_stdin(state, stdin, transport_profile_options) do
    case Transport.send(state.transport_pid, stdin) do
      :ok -> maybe_end_bootstrap_input(state.transport_pid, transport_profile_options)
      {:error, _reason} = error -> error
    end
  end

  defp maybe_end_bootstrap_input(transport_pid, transport_profile_options) do
    if Keyword.get(transport_profile_options, :close_stdin_on_start?, false) do
      Transport.end_input(transport_pid)
    else
      :ok
    end
  end

  defp maybe_defer_close_stdin_on_start(transport_profile_options, nil),
    do: transport_profile_options

  defp maybe_defer_close_stdin_on_start(transport_profile_options, _stdin) do
    Keyword.put(transport_profile_options, :close_stdin_on_start?, false)
  end

  defp record_decision(nil, _), do: :ok

  defp record_decision(h, %{kind: :result, payload: %{status: status}}) do
    decision =
      if status in [:completed, :success, "completed", "success"], do: :completed, else: :failed

    CliSubprocessCore.Attempt.finish(h, decision)
  end

  defp record_decision(h, %{kind: :error, payload: %{severity: severity}})
       when severity in [:fatal, "fatal"], do: CliSubprocessCore.Attempt.finish(h, :failed)

  defp record_decision(_, _), do: :ok

  defp normalize_and_dispatch(state, events) do
    Enum.reduce(events, state, fn event, acc ->
      record_decision(state.attempt, event)
      event = GovernedSecurity.sanitize_event(event, acc.options.governed_authority)

      runtime =
        case event.provider_session_id do
          value when is_binary(value) -> Runtime.put_provider_session_id(acc.runtime, value)
          _ -> acc.runtime
        end

      {normalized, runtime} =
        Runtime.next_event(
          runtime,
          event.kind,
          event.payload,
          raw: event.raw,
          provider_session_id: event.provider_session_id,
          metadata: event.metadata
        )

      dispatch_event(%{acc | runtime: runtime}, normalized)
      %{acc | runtime: runtime}
    end)
  end

  defp session_info(state) do
    transport_info = maybe_transport_info(Transport, state.transport_pid)

    transport_status =
      transport_status(Transport, state.transport_pid, transport_info)

    transport_stderr =
      transport_stderr(Transport, state.transport_pid, transport_info)

    info = %{
      capabilities: state.profile.capabilities(),
      delivery: Delivery.new(state.options.session_event_tag),
      invocation: state.invocation,
      metadata: state.options.metadata,
      profile: state.profile,
      provider: state.provider,
      runtime: Runtime.info(state.runtime),
      session_event_tag: state.options.session_event_tag,
      subscribers: map_size(state.subscribers),
      transport:
        build_transport_snapshot(
          Transport,
          state.transport_pid,
          transport_status,
          transport_stderr,
          transport_info
        )
    }

    sanitize_session_info(info, state.options.governed_authority)
  end

  defp maybe_send_started(%{options: %Options{starter: nil}}), do: :ok

  defp maybe_send_started(%{options: %Options{starter: {pid, ref}}} = state) do
    Kernel.send(pid, {:cli_subprocess_core_session_started, ref, session_info(state)})
    :ok
  end

  defp maybe_put_subscriber(state, nil), do: state
  defp maybe_put_subscriber(state, pid) when is_pid(pid), do: put_subscriber(state, pid, :legacy)

  defp maybe_put_subscriber(state, {pid, tag}) when is_pid(pid) do
    put_subscriber(state, pid, tag)
  end

  defp put_subscriber(state, pid, tag) do
    subscribers =
      case Map.fetch(state.subscribers, pid) do
        {:ok, %{monitor_ref: monitor_ref}} ->
          Map.put(state.subscribers, pid, %{monitor_ref: monitor_ref, tag: tag})

        :error ->
          monitor_ref = Process.monitor(pid)
          Map.put(state.subscribers, pid, %{monitor_ref: monitor_ref, tag: tag})
      end

    %{state | subscribers: subscribers}
  end

  defp remove_subscriber(state, pid) do
    case Map.pop(state.subscribers, pid) do
      {nil, _subscribers} ->
        state

      {%{monitor_ref: monitor_ref}, subscribers} ->
        Process.demonitor(monitor_ref, [:flush])
        %{state | subscribers: subscribers}
    end
  end

  defp remove_subscriber_by_monitor(state, monitor_ref, pid) do
    case Map.get(state.subscribers, pid) do
      %{monitor_ref: ^monitor_ref} -> %{state | subscribers: Map.delete(state.subscribers, pid)}
      _other -> state
    end
  end

  defp dispatch_event(state, %Event{} = event) do
    event = GovernedSecurity.sanitize_event(event, state.options.governed_authority)

    Enum.each(state.subscribers, fn
      {pid, %{tag: :legacy}} ->
        Kernel.send(pid, {:session_event, event})

      {pid, %{tag: tag}} when is_reference(tag) ->
        Kernel.send(pid, {state.options.session_event_tag, tag, {:event, event}})

      _other ->
        :ok
    end)
  end

  defp sanitize_session_info(info, nil), do: info

  defp sanitize_session_info(info, authority) do
    %{
      info
      | invocation: GovernedSecurity.sanitize_invocation(info.invocation),
        metadata: GovernedSecurity.redact(info.metadata, authority),
        runtime: GovernedSecurity.redact(info.runtime, authority),
        transport: GovernedSecurity.redact(info.transport, authority)
    }
  end

  defp await_transport_started(module, transport, timeout_ms \\ @transport_start_timeout_ms)
       when is_atom(module) and is_pid(transport) and is_integer(timeout_ms) and timeout_ms > 0 do
    monitor_ref = Process.monitor(transport)
    deadline_ms = System.monotonic_time(:millisecond) + timeout_ms

    try do
      do_await_transport_started(module, transport, monitor_ref, deadline_ms)
    after
      Process.demonitor(monitor_ref, [:flush])
    end
  end

  defp do_await_transport_started(module, transport, monitor_ref, deadline_ms) do
    case module.status(transport) do
      :connected ->
        :ok

      _status ->
        remaining_ms = deadline_ms - System.monotonic_time(:millisecond)

        if remaining_ms <= 0 do
          {:error, :transport_start_timeout}
        else
          receive do
            {:DOWN, ^monitor_ref, :process, ^transport, reason} ->
              normalize_transport_start_exit(reason)
          after
            min(@transport_start_poll_ms, remaining_ms) ->
              do_await_transport_started(module, transport, monitor_ref, deadline_ms)
          end
        end
    end
  end

  defp normalize_transport_start_exit({:transport, %RuntimeTransportError{} = error}),
    do: {:error, {:transport, error}}

  defp normalize_transport_start_exit(%RuntimeTransportError{} = error),
    do: {:error, {:transport, error}}

  defp normalize_transport_start_exit({:shutdown, %RuntimeTransportError{} = error}),
    do: {:error, {:transport, error}}

  defp normalize_transport_start_exit(:normal), do: :ok
  defp normalize_transport_start_exit(reason), do: {:error, reason}

  defp normalize_transport_start_reason({:transport, %RuntimeTransportError{} = error}),
    do: {:transport, error}

  defp normalize_transport_start_reason(reason), do: reason

  defp maybe_transport_info(module, transport_pid) do
    if function_exported?(module, :info, 1) do
      module.info(transport_pid)
    else
      nil
    end
  end

  defp transport_status(_module, _transport_pid, %{status: status}), do: status
  defp transport_status(module, transport_pid, nil), do: module.status(transport_pid)

  defp transport_stderr(_module, _transport_pid, %{stderr: stderr}), do: stderr
  defp transport_stderr(module, transport_pid, nil), do: module.stderr(transport_pid)

  defp build_transport_snapshot(_module, _transport_pid, status, stderr, nil) do
    %{
      delivery: nil,
      status: status,
      stderr: stderr,
      info: %{}
    }
  end

  defp build_transport_snapshot(
         _module,
         _transport_pid,
         status,
         stderr,
         %{
           delivery: delivery,
           stdout_mode: stdout_mode,
           stdin_mode: stdin_mode,
           pty?: pty?,
           interrupt_mode: interrupt_mode
         } = info
       ) do
    %{
      delivery: delivery,
      status: status,
      stderr: stderr,
      info: TransportInfo.to_map(info),
      stdout_mode: stdout_mode,
      stdin_mode: stdin_mode,
      pty?: pty?,
      interrupt_mode: interrupt_mode
    }
  end

  defp safe_close_transport(module, transport) do
    module.close(transport)
  catch
    :exit, _reason -> :ok
  end

  defp safe_stop_started_session(pid) when is_pid(pid) do
    Process.exit(pid, :normal)
    :ok
  catch
    :exit, _reason -> :ok
  end
end
