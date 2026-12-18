defmodule CliSubprocessCore.ModelCatalogTest do
  use ExUnit.Case, async: true

  alias CliSubprocessCore.ModelCatalog

  describe "ModelCatalog.load/1" do
    test "loads known provider catalogs" do
      assert {:ok, codex_catalog} = ModelCatalog.load(:codex)
      assert codex_catalog.provider == :codex
      assert codex_catalog.catalog_version == "2026-12-11"
      assert codex_catalog.remote_default == "gpt-6.2-sol"

      fixture = File.read!(Path.expand("../fixtures/codex_model_list_20261211.json", __DIR__))
      live = Jason.decode!(fixture)["data"]

      assert Enum.map(codex_catalog.models, & &1.id) == Enum.map(live, & &1["id"])

      for expected <- live do
        model = Enum.find(codex_catalog.models, &(&1.id == expected["id"]))
        assert model.default == expected["isDefault"]
        assert model.default_reasoning_effort == expected["defaultReasoningEffort"]
        assert model.visibility == :internal == expected["hidden"]
        assert model.metadata["display_name"] == expected["displayName"]
        assert model.metadata["description"] == expected["description"]
        assert model.metadata["input_modalities"] == expected["inputModalities"]
        assert model.metadata["supports_personality"] == expected["supportsPersonality"]

        assert model.reasoning_efforts |> Map.keys() |> Enum.sort() ==
                 expected["supportedReasoningEfforts"]
                 |> Enum.map(& &1["reasoningEffort"])
                 |> Enum.sort()
      end

      assert {:ok, claude_catalog} = ModelCatalog.load(:claude)
      assert claude_catalog.provider == :claude
      assert claude_catalog.catalog_version == "2026-12-18"
      assert claude_catalog.remote_default == "sonnet"

      models = Map.new(claude_catalog.models, &{&1.id, &1})
      assert map_size(models) == length(claude_catalog.models)

      for {alias_name, id} <- [
            {"sonnet", "claude-sonnet-5-5"},
            {"opus", "claude-opus-5-5"},
            {"fable", "claude-fable-5-2"},
            {"haiku", "claude-haiku-5-5"}
          ],
          name <- [alias_name, id] do
        model = Map.fetch!(models, name)
        assert model.visibility == :public
        assert model.default_reasoning_effort == "medium"
        assert Enum.sort(Map.keys(model.reasoning_efforts)) == ~w(high low max medium xhigh)
      end

      assert models["claude-mythos-5-2"].visibility == :restricted
      assert models["claude-haiku-4-5-20251001"].reasoning_efforts == %{}
      assert models["claude-fable-5-2"].metadata["cached_read_price_per_mtok_usd"] == 0.20
      assert models["claude-haiku-5-5"].metadata["context_window_tokens"] == 1_000_000
      refute Map.has_key?(models, "claude-opus-5[1m]")

      assert {:ok, amp_catalog} = ModelCatalog.load(:amp)
      assert amp_catalog.provider == :amp
      assert Enum.any?(amp_catalog.models, &(&1.id == "amp-1"))

      assert {:ok, cursor_catalog} = ModelCatalog.load(:cursor)
      assert cursor_catalog.provider == :cursor
      assert cursor_catalog.catalog_version == "2026-12-18"
      assert cursor_catalog.remote_default == "composer-2.5-fast"

      assert Enum.map(cursor_catalog.models, & &1.id) == [
               "composer-2.5-fast",
               "composer-2.5",
               "gpt-5.3-codex",
               "gpt-5.2",
               "claude-4-sonnet",
               "claude-4-sonnet-thinking",
               "gemini-3-flash",
               "GPT-5.6 Sol Extra High",
               "Opus 5.5"
             ]

      assert {:ok, antigravity_catalog} = ModelCatalog.load(:antigravity)
      assert antigravity_catalog.provider == :antigravity
      assert antigravity_catalog.catalog_version == "2026-12-18"
      assert antigravity_catalog.remote_default == "default"

      ids = Enum.map(antigravity_catalog.models, & &1.id)

      assert hd(ids) == "default"
      assert "gemini-4-carbon-high" in ids
      for effort <- ~w(low medium high xhigh), do: assert("gemini-helium-#{effort}" in ids)
      assert "gemini-4-hydrogen-xhigh" in ids
      assert "gemini-pro-orchestrator-g1-pro" in ids
      assert "claude-sonnet-5-5-medium" in ids
    end

    test "returns model_unavailable for missing provider catalog" do
      assert {:error, {:model_unavailable, :missing_provider, _}} =
               ModelCatalog.load(:missing_provider)
    end

    test "loads the embedded catalog when an archive path is not a directory" do
      temp_root =
        Path.join(
          System.tmp_dir!(),
          "cli-subprocess-catalog-#{System.unique_integer([:positive])}"
        )

      archive_path = Path.join(temp_root, "prompt_runner.escript")

      :ok = File.mkdir_p(temp_root)
      :ok = File.write(archive_path, "archive")

      on_exit(fn -> File.rm_rf(temp_root) end)

      assert {:ok, catalog} =
               archive_path
               |> Path.join("priv/models/codex.json")
               |> then(&ModelCatalog.load_from_path(:codex, &1))

      assert catalog.provider == :codex
      assert catalog.remote_default == "gpt-6.2-sol"
    end
  end
end
