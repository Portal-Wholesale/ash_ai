# SPDX-FileCopyrightText: 2024 ash_ai contributors <https://github.com/ash-project/ash_ai/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule AshAi.ToolIncludeNilValuesTest do
  use ExUnit.Case, async: true

  alias __MODULE__.{Domain, Note, Thing}

  defmodule Thing do
    use Ash.Resource, domain: Domain, data_layer: Ash.DataLayer.Ets

    ets do
      private? true
    end

    attributes do
      integer_primary_key :id, writable?: true
      attribute :name, :string, public?: true
      attribute :code, :string, public?: true
    end

    relationships do
      has_many :notes, Note, public?: true
    end

    calculations do
      calculate :label, :string, expr(code), public?: true
    end

    actions do
      defaults [:read, :destroy, create: [:id, :name, :code], update: [:name, :code]]

      action :find, :struct do
        constraints instance_of: __MODULE__
        argument :id, :integer, allow_nil?: false

        run fn input, _context ->
          Ash.get(__MODULE__, input.arguments.id, domain: Domain)
        end
      end
    end
  end

  defmodule Note do
    use Ash.Resource, domain: Domain, data_layer: Ash.DataLayer.Ets

    ets do
      private? true
    end

    attributes do
      integer_primary_key :id, writable?: true
      attribute :body, :string, public?: true
      attribute :tag, :string, public?: true
    end

    relationships do
      belongs_to :thing, Thing, public?: true, attribute_writable?: true, attribute_type: :integer
    end

    actions do
      defaults [:read, create: [:id, :body, :tag, :thing_id]]
    end
  end

  defmodule Domain do
    use Ash.Domain, extensions: [AshAi]

    resources do
      resource Thing
      resource Note
    end

    tools do
      tool :read_things, Thing, :read
      tool :read_things_with_nils, Thing, :read, include_nil_values?: true

      tool :read_things_with_notes, Thing, :read,
        include_nil_values?: true,
        load: [:label, :notes]

      tool :read_selected_with_nils, Thing, :read,
        include_nil_values?: true,
        select: [:name]

      tool :create_thing, Thing, :create
      tool :create_thing_with_nils, Thing, :create, include_nil_values?: true
      tool :update_thing_with_nils, Thing, :update, include_nil_values?: true
      tool :destroy_thing_with_nils, Thing, :destroy, include_nil_values?: true
      tool :find_thing, Thing, :find
      tool :find_thing_with_nils, Thing, :find, include_nil_values?: true
    end
  end

  defp registry do
    {_tools, registry} =
      AshAi.build_tools_and_registry(
        actions: [{Thing, :*}],
        strict: false
      )

    registry
  end

  defp run(tool, arguments) do
    {:ok, json, _raw} = registry()[to_string(tool)].(arguments, context())
    Jason.decode!(json)
  end

  # The default read action pages its results
  defp results(tool), do: run(tool, %{})["results"]

  defp context, do: %{actor: nil, tenant: nil, context: %{}, tool_callbacks: %{}}

  setup do
    Thing
    |> Ash.Changeset.for_create(:create, %{id: 1, name: "Named", code: nil})
    |> Ash.create!(domain: Domain)

    Note
    |> Ash.Changeset.for_create(:create, %{id: 10, body: "Hello", tag: nil, thing_id: 1})
    |> Ash.create!(domain: Domain)

    :ok
  end

  test "by default a nil field is left out of the result" do
    assert [thing] = results(:read_things)
    assert thing["name"] == "Named"
    refute Map.has_key?(thing, "code")
  end

  test "with include_nil_values? a read keeps nil fields as null" do
    assert [%{"id" => 1, "name" => "Named", "code" => nil}] = results(:read_things_with_nils)
  end

  test "loaded calculations and related records keep their nil fields too" do
    assert [thing] = results(:read_things_with_notes)
    assert Map.fetch!(thing, "label") == nil
    assert [%{"body" => "Hello", "tag" => nil}] = thing["notes"]
  end

  test "only selected fields are added, nil or not" do
    assert [thing] = results(:read_selected_with_nils)
    assert thing["name"] == "Named"
    refute Map.has_key?(thing, "code")
  end

  test "create, update and destroy tools keep nil fields" do
    created = run(:create_thing_with_nils, %{"input" => %{"id" => 2, "name" => "Two"}})
    assert %{"id" => 2, "name" => "Two", "code" => nil} = created

    assert %{"name" => nil, "code" => "C"} =
             run(:update_thing_with_nils, %{
               "id" => 2,
               "input" => %{"name" => nil, "code" => "C"}
             })

    assert %{"id" => 2, "name" => nil} = run(:destroy_thing_with_nils, %{"id" => 2})

    plain = run(:create_thing, %{"input" => %{"id" => 3, "name" => "Three"}})
    refute Map.has_key?(plain, "code")
  end

  test "a generic action returning a resource keeps nil fields" do
    assert %{"id" => 1, "code" => nil} = run(:find_thing_with_nils, %{"input" => %{"id" => 1}})
    refute Map.has_key?(run(:find_thing, %{"input" => %{"id" => 1}}), "code")
  end
end
