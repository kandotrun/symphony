defmodule SymphonyElixir.GitHubProjects.Client do
  @moduledoc """
  GitHub GraphQL client for GitHub Projects v2-backed issue orchestration.
  """

  require Logger

  alias SymphonyElixir.{Config, Linear.Issue}

  @issue_page_size 50
  @field_value_page_size 20

  @project_items_query """
  query SymphonyGitHubProjectItems($projectOwner: String!, $projectNumber: Int!, $first: Int!, $after: String) {
    PROJECT_OWNER(login: $projectOwner) {
      projectV2(number: $projectNumber) {
        id
        items(first: $first, after: $after) {
          nodes {
            id
            content {
              __typename
              ... on Issue {
                id
                number
                title
                body
                url
                state
                repository {
                  nameWithOwner
                }
                labels(first: 100) {
                  nodes {
                    name
                  }
                }
                createdAt
                updatedAt
              }
            }
            fieldValues(first: 20) {
              nodes {
                __typename
                ... on ProjectV2ItemFieldSingleSelectValue {
                  name
                  field {
                    ... on ProjectV2SingleSelectField {
                      name
                    }
                  }
                }
              }
            }
          }
          pageInfo {
            hasNextPage
            endCursor
          }
        }
      }
    }
  }
  """

  @project_items_by_issue_query """
  query SymphonyGitHubProjectItemsByIssue($ids: [ID!]!, $first: Int!) {
    nodes(ids: $ids) {
      __typename
      ... on Issue {
        id
        number
        title
        body
        url
        state
        repository {
          nameWithOwner
        }
        labels(first: 100) {
          nodes {
            name
          }
        }
        createdAt
        updatedAt
        projectItems(first: $first) {
          nodes {
            id
            fieldValues(first: 20) {
              nodes {
                __typename
                ... on ProjectV2ItemFieldSingleSelectValue {
                  name
                  field {
                    ... on ProjectV2SingleSelectField {
                      name
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
  """

  @status_options_query """
  query SymphonyGitHubProjectV2StatusOptions($issueId: ID!, $projectOwner: String!, $projectNumber: Int!) {
    node(id: $issueId) {
      ... on Issue {
        projectItems(first: 50) {
          nodes {
            id
            project {
              id
            }
          }
        }
      }
    }
    PROJECT_OWNER(login: $projectOwner) {
      projectV2(number: $projectNumber) {
        fields(first: 50) {
          nodes {
            __typename
            ... on ProjectV2SingleSelectField {
              id
              name
              options {
                id
                name
              }
            }
          }
        }
      }
    }
  }
  """

  @update_status_mutation """
  mutation SymphonyUpdateProjectV2ItemFieldValue($projectId: ID!, $itemId: ID!, $fieldId: ID!, $optionId: String!) {
    updateProjectV2ItemFieldValue(input: {projectId: $projectId, itemId: $itemId, fieldId: $fieldId, value: {singleSelectOptionId: $optionId}}) {
      projectV2Item {
        id
      }
    }
  }
  """

  @add_comment_mutation """
  mutation SymphonyGitHubAddIssueComment($issueId: ID!, $body: String!) {
    addComment(input: {subjectId: $issueId, body: $body}) {
      commentEdge {
        node {
          id
        }
      }
    }
  }
  """

  @spec fetch_candidate_issues() :: {:ok, [Issue.t()]} | {:error, term()}
  def fetch_candidate_issues do
    tracker = Config.settings!().tracker
    fetch_issues_by_states(tracker.active_states)
  end

  @spec fetch_issues_by_states([String.t()]) :: {:ok, [Issue.t()]} | {:error, term()}
  def fetch_issues_by_states(state_names) when is_list(state_names) do
    tracker = Config.settings!().tracker

    fetch_issues_by_states_for_test(state_names, &graphql/2,
      owner: tracker.owner,
      repo: tracker.repo,
      project_number: tracker.project_number,
      project_owner: tracker.project_owner,
      project_owner_type: tracker.project_owner_type,
      status_field: tracker.status_field
    )
  end

  @spec fetch_issue_states_by_ids([String.t()]) :: {:ok, [Issue.t()]} | {:error, term()}
  def fetch_issue_states_by_ids(issue_ids) when is_list(issue_ids) do
    tracker = Config.settings!().tracker
    ids = Enum.uniq(issue_ids)

    case ids do
      [] ->
        {:ok, []}

      ids ->
        query = project_owner_query(@project_items_by_issue_query, tracker.project_owner_type)
        variables = %{ids: ids, first: @field_value_page_size}

        with {:ok, body} <- graphql(query, variables) do
          {:ok,
           body
           |> get_in(["data", "nodes"])
           |> normalize_issue_nodes("#{tracker.owner}/#{tracker.repo}", tracker.status_field)}
        end
    end
  end

  @spec add_issue_comment(String.t(), String.t()) :: :ok | {:error, term()}
  def add_issue_comment(issue_id, body) when is_binary(issue_id) and is_binary(body) do
    with {:ok, response} <- graphql(@add_comment_mutation, %{issueId: issue_id, body: body}),
         comment_id when is_binary(comment_id) <- get_in(response, ["data", "addComment", "commentEdge", "node", "id"]) do
      :ok
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :comment_create_failed}
    end
  end

  @spec update_issue_status(String.t(), String.t()) :: :ok | {:error, term()}
  def update_issue_status(issue_id, state_name) when is_binary(issue_id) and is_binary(state_name) do
    tracker = Config.settings!().tracker

    update_issue_status_for_test(issue_id, state_name, &graphql/2,
      project_number: tracker.project_number,
      project_owner: tracker.project_owner,
      project_owner_type: tracker.project_owner_type,
      status_field: tracker.status_field
    )
  end

  @spec graphql(String.t(), map()) :: {:ok, map()} | {:error, term()}
  def graphql(query, variables) when is_binary(query) and is_map(variables) do
    tracker = Config.settings!().tracker

    with {:ok, headers} <- graphql_headers(tracker.api_key),
         {:ok, %{status: 200, body: body}} <- post_graphql_request(%{query: query, variables: variables}, headers),
         :ok <- graphql_errors(body) do
      {:ok, body}
    else
      {:ok, response} ->
        Logger.error("GitHub GraphQL request failed status=#{response.status}")
        {:error, {:github_api_status, response.status}}

      {:error, reason} ->
        Logger.error("GitHub GraphQL request failed: #{inspect(reason)}")
        {:error, reason}
    end
  end

  @doc false
  @spec normalize_project_item_for_test(map(), String.t(), String.t()) :: Issue.t() | nil
  def normalize_project_item_for_test(item, repo_full_name, status_field) do
    normalize_project_item(item, repo_full_name, status_field)
  end

  @doc false
  @spec fetch_issues_by_states_for_test(
          [String.t()],
          (String.t(), map() -> {:ok, map()} | {:error, term()}),
          keyword()
        ) :: {:ok, [Issue.t()]} | {:error, term()}
  def fetch_issues_by_states_for_test(state_names, graphql_fun, opts)
      when is_list(state_names) and is_function(graphql_fun, 2) and is_list(opts) do
    normalized_states = state_names |> Enum.map(&to_string/1) |> Enum.uniq()

    case normalized_states do
      [] ->
        {:ok, []}

      states ->
        do_fetch_project_items(states, graphql_fun, opts, nil, [])
    end
  end

  @doc false
  @spec update_issue_status_for_test(
          String.t(),
          String.t(),
          (String.t(), map() -> {:ok, map()} | {:error, term()}),
          keyword()
        ) :: :ok | {:error, term()}
  def update_issue_status_for_test(issue_id, state_name, graphql_fun, opts)
      when is_binary(issue_id) and is_binary(state_name) and is_function(graphql_fun, 2) and is_list(opts) do
    query = project_owner_query(@status_options_query, Keyword.fetch!(opts, :project_owner_type))

    variables = %{
      issueId: issue_id,
      projectOwner: Keyword.fetch!(opts, :project_owner),
      projectNumber: Keyword.fetch!(opts, :project_number),
      statusField: Keyword.fetch!(opts, :status_field),
      stateName: state_name
    }

    with {:ok, response} <- graphql_fun.(query, variables),
         {:ok, ids} <- resolve_status_update_ids(response, state_name, Keyword.fetch!(opts, :status_field)),
         {:ok, update_response} <- graphql_fun.(@update_status_mutation, ids),
         item_id when is_binary(item_id) <-
           get_in(update_response, ["data", "updateProjectV2ItemFieldValue", "projectV2Item", "id"]) do
      :ok
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :issue_update_failed}
    end
  end

  defp do_fetch_project_items(states, graphql_fun, opts, after_cursor, acc_issues) do
    query = project_owner_query(@project_items_query, Keyword.fetch!(opts, :project_owner_type))

    variables = %{
      projectOwner: Keyword.fetch!(opts, :project_owner),
      projectNumber: Keyword.fetch!(opts, :project_number),
      statusNames: states,
      first: @issue_page_size,
      after: after_cursor
    }

    repo_full_name = "#{Keyword.fetch!(opts, :owner)}/#{Keyword.fetch!(opts, :repo)}"
    status_field = Keyword.fetch!(opts, :status_field)

    with {:ok, body} <- graphql_fun.(query, variables),
         {:ok, nodes, page_info} <- decode_project_items_page(body, opts) do
      page_issues =
        nodes
        |> Enum.map(&normalize_project_item(&1, repo_full_name, status_field))
        |> Enum.reject(&is_nil/1)
        |> Enum.filter(&(&1.state in states))

      updated_acc = acc_issues ++ page_issues
      maybe_fetch_next_project_items(page_info, states, graphql_fun, opts, updated_acc)
    end
  end

  defp maybe_fetch_next_project_items(%{"hasNextPage" => true, "endCursor" => cursor}, states, graphql_fun, opts, acc_issues)
       when is_binary(cursor) do
    do_fetch_project_items(states, graphql_fun, opts, cursor, acc_issues)
  end

  defp maybe_fetch_next_project_items(%{"hasNextPage" => true}, _states, _graphql_fun, _opts, _acc_issues) do
    {:error, :github_missing_end_cursor}
  end

  defp maybe_fetch_next_project_items(_page_info, _states, _graphql_fun, _opts, acc_issues) do
    {:ok, acc_issues}
  end

  defp decode_project_items_page(body, opts) do
    owner_key = owner_key(Keyword.fetch!(opts, :project_owner_type))

    case get_in(body, ["data", owner_key, "projectV2", "items"]) do
      %{"nodes" => nodes, "pageInfo" => page_info} when is_list(nodes) and is_map(page_info) ->
        {:ok, nodes, page_info}

      _ ->
        {:error, :github_unknown_payload}
    end
  end

  defp normalize_issue_nodes(nodes, repo_full_name, status_field) when is_list(nodes) do
    nodes
    |> Enum.flat_map(&issue_node_to_project_items/1)
    |> Enum.map(&normalize_project_item(&1, repo_full_name, status_field))
    |> Enum.reject(&is_nil/1)
  end

  defp normalize_issue_nodes(_nodes, _repo_full_name, _status_field), do: []

  defp issue_node_to_project_items(%{"__typename" => "Issue"} = issue) do
    issue
    |> get_in(["projectItems", "nodes"])
    |> case do
      items when is_list(items) ->
        Enum.map(items, fn item -> Map.put(item, "content", Map.delete(issue, "projectItems")) end)

      _ ->
        []
    end
  end

  defp issue_node_to_project_items(_node), do: []

  defp normalize_project_item(%{"content" => %{"__typename" => "Issue"} = content} = item, repo_full_name, status_field) do
    if get_in(content, ["repository", "nameWithOwner"]) == repo_full_name do
      status = project_item_status(item, status_field)

      %Issue{
        id: content["id"],
        identifier: "##{content["number"]}",
        title: content["title"],
        description: content["body"],
        priority: nil,
        state: status || content["state"],
        branch_name: branch_name(content["number"]),
        url: content["url"],
        labels: label_names(content),
        blocked_by: [],
        created_at: parse_timestamp(content["createdAt"]),
        updated_at: parse_timestamp(content["updatedAt"])
      }
    end
  end

  defp normalize_project_item(_item, _repo_full_name, _status_field), do: nil

  defp project_item_status(item, status_field) do
    item
    |> get_in(["fieldValues", "nodes"])
    |> case do
      values when is_list(values) ->
        Enum.find_value(values, fn
          %{"__typename" => "ProjectV2ItemFieldSingleSelectValue", "name" => name, "field" => %{"name" => ^status_field}} ->
            name

          _ ->
            nil
        end)

      _ ->
        nil
    end
  end

  defp label_names(content) do
    content
    |> get_in(["labels", "nodes"])
    |> case do
      labels when is_list(labels) ->
        labels
        |> Enum.map(& &1["name"])
        |> Enum.filter(&is_binary/1)
        |> Enum.map(&String.downcase/1)

      _ ->
        []
    end
  end

  defp branch_name(number), do: "symphony/issue-#{number}"

  defp parse_timestamp(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} -> datetime
      _ -> nil
    end
  end

  defp parse_timestamp(_value), do: nil

  defp resolve_status_update_ids(response, state_name, status_field) do
    with {:ok, item_id, project_id} <- resolve_project_item(response),
         {:ok, field_id, option_id} <- resolve_status_field_option(response, state_name, status_field) do
      {:ok, %{projectId: project_id, itemId: item_id, fieldId: field_id, optionId: option_id}}
    end
  end

  defp resolve_project_item(response) do
    response
    |> get_in(["data", "node", "projectItems", "nodes"])
    |> case do
      [%{"id" => item_id, "project" => %{"id" => project_id}} | _]
      when is_binary(item_id) and is_binary(project_id) ->
        {:ok, item_id, project_id}

      _ ->
        {:error, :missing_project_item}
    end
  end

  defp resolve_status_field_option(response, state_name, status_field) do
    response
    |> project_fields_nodes()
    |> Enum.find_value(fn
      %{"__typename" => "ProjectV2SingleSelectField", "id" => field_id, "name" => ^status_field, "options" => options} ->
        case Enum.find(options, &(&1["name"] == state_name)) do
          %{"id" => option_id} -> {:ok, field_id, option_id}
          _ -> nil
        end

      _ ->
        nil
    end)
    |> case do
      {:ok, field_id, option_id} -> {:ok, field_id, option_id}
      _ -> {:error, :missing_status_option}
    end
  end

  defp project_fields_nodes(response) do
    Enum.find_value(["organization", "user"], [], fn owner_key ->
      case get_in(response, ["data", owner_key, "projectV2", "fields", "nodes"]) do
        nodes when is_list(nodes) -> nodes
        _ -> nil
      end
    end)
  end

  defp project_owner_query(query, "user"), do: String.replace(query, "PROJECT_OWNER", "user")
  defp project_owner_query(query, _owner_type), do: String.replace(query, "PROJECT_OWNER", "organization")

  defp owner_key("user"), do: "user"
  defp owner_key(_owner_type), do: "organization"

  defp graphql_headers(nil), do: {:error, :missing_github_api_token}

  defp graphql_headers(api_key) when is_binary(api_key) do
    {:ok,
     [
       {"authorization", "Bearer #{api_key}"},
       {"accept", "application/vnd.github+json"},
       {"content-type", "application/json"}
     ]}
  end

  defp post_graphql_request(payload, headers) do
    Req.post("https://api.github.com/graphql", json: payload, headers: headers, receive_timeout: 30_000)
  end

  defp graphql_errors(%{"errors" => errors}) when is_list(errors), do: {:error, {:github_graphql_errors, errors}}
  defp graphql_errors(_body), do: :ok
end
