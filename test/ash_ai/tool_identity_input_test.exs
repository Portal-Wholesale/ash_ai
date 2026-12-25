# SPDX-FileCopyrightText: 2024 ash_ai contributors <https://github.com/ash-project/ash_ai/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule AshAi.ToolIdentityInputTest do
  use ExUnit.Case, async: true

  alias __MODULE__.{Domain, Thing}

  defmodule Thing do
    use Ash.Resource, domain: Domain, data_layer: Ash.DataLayer.Ets

    ets do
      private? true
    end

    attributes do
      integer_primary_key :id, writable?: true
      attribute :public_id, :string, public?: true, allow_nil?: false
      attribute :name, :string, public?: true
    end

    identities do
      identity :public_id, [:public_id], pre_check_with: Domain
    end

    actions do
      defaults [:read, :create, :destroy]
      default_accept [:id, :public_id, :name]

      update :update do
        primary? true
        accept [:name]
      end
    end
  end

  defmodule Domain do
    use Ash.Domain, extensions: [AshAi]

    resources do
      resource Thing
    end

    tools do
      tool :update_thing, Thing, :update,
        identity: :public_id,
        identity_input: [public_id: :thing_public_id]

      tool :destroy_thing, Thing, :destroy,
        identity: :public_id,
        identity_input: [public_id: :thing_public_id]

      tool :update_thing_by_pk, Thing, :update, identity_input: [id: :thing_id]

      tool :update_thing_plain, Thing, :update, identity: :public_id
    end
  end

  defp tool(name, opts \\ [strict: false]) do
    AshAi.list_tools([actions: [{Thing, [:update, :destroy]}]] ++ opts)
    |> Enum.find(&(&1.name == to_string(name)))
  end

  defp registry do
    {_tools, registry} =
      AshAi.build_tools_and_registry(actions: [{Thing, [:update, :destroy]}], strict: false)

    registry
  end

  defp context, do: %{actor: nil, tenant: nil, context: %{}, tool_callbacks: %{}}

  setup do
    for i <- 1..2 do
      Thing
      |> Ash.Changeset.for_create(:create, %{id: i, public_id: "pub-#{i}", name: "Name #{i}"})
      |> Ash.create!(domain: Domain)
    end

    :ok
  end

  describe "schema" do
    test "names the identity key by its identity_input name, and requires it" do
      schema = tool(:update_thing).parameter_schema

      assert schema["properties"]["thing_public_id"]["type"] == "string"
      refute Map.has_key?(schema["properties"], "public_id")
      assert "thing_public_id" in schema["required"]
      refute "public_id" in schema["required"]
    end

    test "renames the primary key when the tool addresses records by it" do
      schema = tool(:update_thing_by_pk).parameter_schema

      assert schema["properties"]["thing_id"]["type"] == "integer"
      refute Map.has_key?(schema["properties"], "id")
      assert "thing_id" in schema["required"]
    end

    test "strict mode keeps the renamed key required and non-nullable" do
      schema = tool(:update_thing, strict: true).parameter_schema

      assert schema["properties"]["thing_public_id"]["type"] == "string"
      assert "thing_public_id" in schema["required"]
    end

    test "a tool without identity_input keeps the attribute name" do
      schema = tool(:update_thing_plain).parameter_schema

      assert Map.has_key?(schema["properties"], "public_id")
      assert "public_id" in schema["required"]
    end
  end

  describe "execution" do
    test "an update reads the record's identity from the renamed input" do
      assert {:ok, _json, updated} =
               registry()["update_thing"].(
                 %{"thing_public_id" => "pub-2", "input" => %{"name" => "Renamed"}},
                 context()
               )

      assert updated.id == 2
      assert updated.name == "Renamed"
      assert Ash.get!(Thing, 1, domain: Domain).name == "Name 1"
    end

    test "a destroy reads the record's identity from the renamed input" do
      assert {:ok, _json, destroyed} =
               registry()["destroy_thing"].(%{"thing_public_id" => "pub-1"}, context())

      assert destroyed.id == 1
      assert {:error, _} = Ash.get(Thing, 1, domain: Domain)
      assert Ash.get!(Thing, 2, domain: Domain)
    end

    test "the renamed primary key is cast to the attribute's type" do
      assert {:ok, _json, updated} =
               registry()["update_thing_by_pk"].(
                 %{"thing_id" => "2", "input" => %{"name" => "Renamed"}},
                 context()
               )

      assert updated.id == 2
    end

    test "the attribute's own name no longer addresses the record" do
      assert {:error, "Missing required identity argument: thing_public_id"} =
               registry()["update_thing"].(
                 %{"public_id" => "pub-2", "input" => %{"name" => "Renamed"}},
                 context()
               )

      assert Ash.get!(Thing, 2, domain: Domain).name == "Name 2"
    end

    test "an uncastable value is reported under the renamed input" do
      assert {:error, message} =
               registry()["update_thing_by_pk"].(
                 %{"thing_id" => "not-an-integer", "input" => %{"name" => "Renamed"}},
                 context()
               )

      assert message =~ "Invalid value for identity argument thing_id"
    end

    test "a filter map is not accepted as the renamed identity value" do
      assert {:error, message} =
               registry()["update_thing"].(
                 %{"thing_public_id" => %{"not_eq" => "pub-1"}, "input" => %{"name" => "X"}},
                 context()
               )

      assert message =~ "Invalid value for identity argument thing_public_id"
      assert Ash.get!(Thing, 2, domain: Domain).name == "Name 2"
    end
  end

  describe "validation" do
    test "identity_inputs refuses a key that is not one of the identity's keys" do
      assert_raise ArgumentError, ~r/`identity_input` names :name/, fn ->
        AshAi.Tool.identity_inputs(Thing, :public_id, name: :thing_name)
      end
    end

    test "identity_inputs refuses `input` as a name" do
      assert_raise ArgumentError, ~r/its own name other than `input`/, fn ->
        AshAi.Tool.identity_inputs(Thing, :public_id, public_id: :input)
      end
    end

    test "a tool naming a non-identity key does not compile" do
      assert_raise Spark.Error.DslError, ~r/`identity_input` names :name/, fn ->
        define_domain(:BadKey, """
        tool :bad, #{inspect(Thing)}, :update,
          identity: :public_id,
          identity_input: [name: :thing_name]
        """)
      end
    end

    test "identity_input on a create tool does not compile" do
      assert_raise Spark.Error.DslError, ~r/only be used with update and destroy tools/, fn ->
        define_domain(:BadCreate, """
        tool :bad, #{inspect(Thing)}, :create, identity_input: [id: :thing_id]
        """)
      end
    end
  end

  defp define_domain(name, tools) do
    Code.eval_string("""
    defmodule #{inspect(__MODULE__)}.#{name} do
      use Ash.Domain, extensions: [AshAi], validate_config_inclusion?: false

      resources do
        resource #{inspect(Thing)}
      end

      tools do
        #{tools}
      end
    end
    """)
  end
end
