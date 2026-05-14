defmodule SymphonyElixir.GitHubProjects.ClientTest do
  use SymphonyElixir.TestSupport

  alias SymphonyElixir.GitHubProjects.Client, as: GitHubProjectsClient

  test "normalizes project items to issues and filters by repo and status" do
    payload = %{
      "id" => "PVTI_item_1",
      "content" => %{
        "__typename" => "Issue",
        "id" => "I_issue_1",
        "number" => 42,
        "title" => "実装する",
        "body" => "body",
        "url" => "https://github.com/TSUQREA/trac/issues/42",
        "state" => "OPEN",
        "repository" => %{"nameWithOwner" => "TSUQREA/trac"},
        "labels" => %{"nodes" => [%{"name" => "実装"}, %{"name" => "P1: 高優先"}]},
        "createdAt" => "2026-05-14T00:00:00Z",
        "updatedAt" => "2026-05-14T01:00:00Z"
      },
      "fieldValues" => %{
        "nodes" => [
          %{
            "__typename" => "ProjectV2ItemFieldSingleSelectValue",
            "name" => "Todo",
            "field" => %{"name" => "Status"}
          }
        ]
      }
    }

    assert %Issue{} = issue = GitHubProjectsClient.normalize_project_item_for_test(payload, "TSUQREA/trac", "Status")
    assert issue.id == "I_issue_1"
    assert issue.identifier == "#42"
    assert issue.title == "実装する"
    assert issue.description == "body"
    assert issue.state == "Todo"
    assert issue.url == "https://github.com/TSUQREA/trac/issues/42"
    assert issue.labels == ["実装", "p1: 高優先"]
    assert issue.branch_name == "symphony/issue-42"
    assert issue.created_at == ~U[2026-05-14 00:00:00Z]
    assert issue.updated_at == ~U[2026-05-14 01:00:00Z]

    refute GitHubProjectsClient.normalize_project_item_for_test(payload, "TSUQREA/os", "Status")
  end

  test "fetches project issues by status with pagination" do
    first_page = %{
      "data" => %{
        "organization" => %{
          "projectV2" => %{
            "id" => "PVT_project",
            "items" => %{
              "nodes" => [project_item("I_1", 1, "Todo")],
              "pageInfo" => %{"hasNextPage" => true, "endCursor" => "cursor-1"}
            }
          }
        }
      }
    }

    second_page = %{
      "data" => %{
        "organization" => %{
          "projectV2" => %{
            "id" => "PVT_project",
            "items" => %{
              "nodes" => [project_item("I_2", 2, "In Progress")],
              "pageInfo" => %{"hasNextPage" => false, "endCursor" => nil}
            }
          }
        }
      }
    }

    calls = :counters.new(1, [])

    graphql_fun = fn query, variables ->
      assert query =~ "projectV2"
      :counters.add(calls, 1, 1)
      call_number = :counters.get(calls, 1)

      case call_number do
        1 ->
          assert variables.statusNames == ["Todo", "In Progress"]
          assert variables.after == nil
          {:ok, first_page}

        2 ->
          assert variables.after == "cursor-1"
          {:ok, second_page}
      end
    end

    assert {:ok, issues} =
             GitHubProjectsClient.fetch_issues_by_states_for_test(["Todo", "In Progress"], graphql_fun,
               owner: "TSUQREA",
               repo: "trac",
               project_number: 7,
               project_owner: "TSUQREA",
               project_owner_type: "organization",
               status_field: "Status"
             )

    assert Enum.map(issues, & &1.id) == ["I_1", "I_2"]
  end

  test "updates project status by resolving item, field, and option ids" do
    graphql_fun = fn query, variables ->
      cond do
        query =~ "ProjectV2StatusOptions" ->
          assert variables.statusField == "Status"
          assert variables.stateName == "Human Review"

          {:ok,
           %{
             "data" => %{
               "node" => %{
                 "projectItems" => %{
                   "nodes" => [%{"id" => "PVTI_item", "project" => %{"id" => "PVT_project"}}]
                 }
               },
               "organization" => %{
                 "projectV2" => %{
                   "fields" => %{
                     "nodes" => [
                       %{
                         "__typename" => "ProjectV2SingleSelectField",
                         "id" => "PVTSSF_status",
                         "name" => "Status",
                         "options" => [%{"id" => "option-review", "name" => "Human Review"}]
                       }
                     ]
                   }
                 }
               }
             }
           }}

        query =~ "UpdateProjectV2ItemFieldValue" ->
          assert variables.projectId == "PVT_project"
          assert variables.itemId == "PVTI_item"
          assert variables.fieldId == "PVTSSF_status"
          assert variables.optionId == "option-review"
          {:ok, %{"data" => %{"updateProjectV2ItemFieldValue" => %{"projectV2Item" => %{"id" => "PVTI_item"}}}}}
      end
    end

    assert :ok =
             GitHubProjectsClient.update_issue_status_for_test("I_issue", "Human Review", graphql_fun,
               project_number: 7,
               project_owner: "TSUQREA",
               project_owner_type: "organization",
               status_field: "Status"
             )
  end

  defp project_item(id, number, status) do
    %{
      "id" => "PVTI_#{number}",
      "content" => %{
        "__typename" => "Issue",
        "id" => id,
        "number" => number,
        "title" => "Issue #{number}",
        "body" => "Body #{number}",
        "url" => "https://github.com/TSUQREA/trac/issues/#{number}",
        "state" => "OPEN",
        "repository" => %{"nameWithOwner" => "TSUQREA/trac"},
        "labels" => %{"nodes" => []},
        "createdAt" => "2026-05-14T00:00:00Z",
        "updatedAt" => "2026-05-14T00:00:00Z"
      },
      "fieldValues" => %{
        "nodes" => [
          %{
            "__typename" => "ProjectV2ItemFieldSingleSelectValue",
            "name" => status,
            "field" => %{"name" => "Status"}
          }
        ]
      }
    }
  end
end
