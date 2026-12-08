# frozen_string_literal: true

require "rails_helper"

class FakeMigrationHttp
  Response = Struct.new(:code, :body)

  def initialize(groups:, notices:)
    @groups = groups
    @notices = notices
  end

  def get(url, headers:, query:)
    if url.end_with?("/groups")
      Response.new(200, {"count" => @groups.size, "groups" => @groups}.to_json)
    else
      Response.new(200, {"count" => @notices.size, "notices" => @notices}.to_json)
    end
  end
end

RSpec.describe Errbit::AirbrakeMigration do
  def notice(id, time)
    {
      "id" => id,
      "createdAt" => time,
      "errors" => [{
        "type" => "RuntimeError",
        "message" => "boom",
        "backtrace" => [{"file" => "app/x.rb", "line" => 10, "function" => "call"}]
      }],
      "context" => {
        "environment" => "production", "component" => "UsersController", "action" => "show",
        "url" => "https://x/users/1", "rootDirectory" => "/app", "version" => "rev1"
      },
      "params" => {"id" => "1"},
      "environment" => {"REQUEST_METHOD" => "GET"},
      "session" => {}
    }
  end

  let(:app) { App.create!(name: "Vanlo") }
  let(:groups) { [{"id" => "g1", "resolved" => false}] }
  let(:notices) { [notice("n1", "2019-02-01T10:00:00Z"), notice("n2", "2019-03-01T12:00:00Z")] }
  let(:http) { FakeMigrationHttp.new(groups: groups, notices: notices) }
  let(:api) do
    Errbit::AirbrakeApi.new(base_url: "https://airbrake.test", token: "token", project_id: "1", http: http)
  end
  let(:migration) { described_class.new(app: app, api: api) }

  it "copies the group and its notices with their original times" do
    result = migration.run

    expect(result.groups_copied).to eq(1)
    expect(result.notices_copied).to eq(2)

    problem = app.problems.sole
    expect(problem.airbrake_group_id).to eq("g1")
    expect(problem.notices_count).to eq(2)
    expect(problem.first_notice_at).to be_within(1.second).of(Time.parse("2019-02-01T10:00:00Z"))
    expect(problem.last_notice_at).to be_within(1.second).of(Time.parse("2019-03-01T12:00:00Z"))
    expect(Notice.order_by(:created_at.asc).map { |n| n.created_at.utc })
      .to eq([Time.parse("2019-02-01T10:00:00Z"), Time.parse("2019-03-01T12:00:00Z")])
    expect(problem.resolved).to be(false)
  end

  it "is idempotent: a second run copies nothing and creates no duplicates" do
    migration.run

    result = described_class.new(app: app, api: api).run

    expect(result.groups_skipped).to eq(1)
    expect(result.notices_skipped).to eq(2)
    expect(app.problems.count).to eq(1)
    expect(Notice.count).to eq(2)
  end

  it "matches a later notice from the same code path to the migrated group" do
    migration.run
    problem = app.problems.sole

    attrs = api.map_notice(notices.first)
    backtrace = Backtrace.find_or_create(attrs[:backtrace])
    notice = Notice.new(
      app: app, message: attrs[:message], error_class: attrs[:error_class], backtrace: backtrace,
      request: attrs[:request], server_environment: attrs[:server_environment], notifier: attrs[:notifier]
    )
    fingerprint = app.notice_fingerprinter.generate(app.api_key, notice, backtrace)

    err = app.find_or_create_err!(error_class: attrs[:error_class], environment: attrs[:environment], fingerprint: fingerprint)

    expect(err.problem).to eq(problem)
  end

  it "marks a resolved Airbrake group resolved in Errbit" do
    groups.first["resolved"] = true

    migration.run

    expect(app.problems.sole.resolved).to be(true)
  end
end
