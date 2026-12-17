# frozen_string_literal: true

require "rails_helper"

# Serves fixed pages per path/page. `counts` is the total the real API reports.
class FakeAirbrakeHttp
  Response = Struct.new(:code, :body)

  def initialize(pages:, counts: {})
    @pages = pages
    @counts = counts
  end

  def get(url, headers:, query:)
    path = url.sub(%r{\Ahttps://airbrake\.test/api/v4/projects/1/}, "")
    key = (path == "groups") ? "groups" : "notices"
    list = @pages.dig(path, query[:page]) || []
    Response.new(200, {"count" => @counts.fetch(path, list.size), key => list}.to_json)
  end
end

RSpec.describe Errbit::AirbrakeApi do
  def group(id) = {"id" => id, "environment" => "production", "resolved" => false}

  def builds_api(pages, counts: {})
    described_class.new(
      base_url: "https://airbrake.test", token: "token", project_id: "1",
      http: FakeAirbrakeHttp.new(pages: pages, counts: counts), page_size: 2
    )
  end

  it "enumerates every page of groups" do
    api = builds_api({"groups" => {1 => [group("g1"), group("g2")], 2 => [group("g3")]}}, counts: {"groups" => 3})

    expect(api.groups.map { |g| g["id"] }).to eq(%w[g1 g2 g3])
  end

  it "enumerates every page of a group's notices" do
    notices = [{"id" => "n1"}, {"id" => "n2"}, {"id" => "n3"}]
    api = builds_api({"groups/g1/notices" => {1 => notices.first(2), 2 => notices.last(1)}},
      counts: {"groups/g1/notices" => 3})

    expect(api.notices("g1").map { |n| n["id"] }).to eq(%w[n1 n2 n3])
  end

  it "maps an Airbrake notice to the shape Errbit's own parser produces" do
    api = builds_api({})
    raw = {
      "id" => 42,
      "createdAt" => "2019-02-01T10:00:00Z",
      "errors" => [{
        "type" => "RuntimeError",
        "message" => "boom",
        "backtrace" => [{"file" => "app/x.rb", "line" => 10, "function" => "call"}]
      }],
      "context" => {
        "environment" => "beta", "component" => "UsersController", "action" => "show",
        "url" => "https://x/users/1", "rootDirectory" => "/app", "version" => "abc123"
      },
      "params" => {"id" => "1"},
      "environment" => {"REQUEST_METHOD" => "GET"},
      "session" => {}
    }

    mapped = api.map_notice(raw)

    expect(mapped[:airbrake_id]).to eq("42")
    expect(mapped[:error_class]).to eq("RuntimeError")
    expect(mapped[:environment]).to eq("beta")
    expect(mapped[:backtrace]).to eq([{method: "call", file: "app/x.rb", number: 10, column: nil}])
    expect(mapped[:request]).to include("component" => "UsersController", "action" => "show", "url" => "https://x/users/1")
    expect(mapped[:server_environment]).to include("environment-name" => "beta", "project-root" => "/app", "app-version" => "abc123")
    expect(mapped[:created_at]).to eq(Time.parse("2019-02-01T10:00:00Z"))
  end

  it "refuses to build a client without a token or project id" do
    expect { described_class.from_env({}) }.to raise_error(described_class::Error, /must be set/)
  end
end
