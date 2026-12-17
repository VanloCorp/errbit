# frozen_string_literal: true

require "rails_helper"

class FakeMigrationHttp
  Response = Struct.new(:code, :body)

  # notices: an Array served for every group, or a Hash of group id => Array.
  def initialize(groups:, notices:)
    @groups = groups
    @notices = notices
  end

  def get(url, headers:, query:)
    if url.end_with?("/groups")
      Response.new(200, {"count" => @groups.size, "groups" => @groups}.to_json)
    else
      list = @notices.is_a?(Hash) ? @notices.fetch(url[%r{groups/([^/]+)/notices}, 1], []) : @notices
      Response.new(200, {"count" => list.size, "notices" => list}.to_json)
    end
  end
end

RSpec.describe Errbit::AirbrakeMigration do
  def notice(id, time, message: "boom", line: 10)
    {
      "id" => id,
      "createdAt" => time,
      "errors" => [{
        "type" => "RuntimeError",
        "message" => message,
        "backtrace" => [{"file" => "app/x.rb", "line" => line, "function" => "call"}]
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

  def later_err(raw)
    attrs = api.map_notice(raw)
    backtrace = Backtrace.find_or_create(attrs[:backtrace])
    notice = Notice.new(
      app: app, message: attrs[:message], error_class: attrs[:error_class], backtrace: backtrace,
      request: attrs[:request], server_environment: attrs[:server_environment], notifier: attrs[:notifier]
    )
    fingerprint = app.notice_fingerprinter.generate(app.api_key, notice, backtrace)
    app.find_or_create_err!(error_class: attrs[:error_class], environment: attrs[:environment], fingerprint: fingerprint)
  end

  context "when the group's notices differ in message and stack" do
    let(:notices) do
      [notice("n1", "2019-02-01T10:00:00Z"),
        notice("n2", "2019-03-01T12:00:00Z", message: "Couldn't find User with id=7", line: 42)]
    end

    it "matches a later notice of either variant to the migrated group" do
      migration.run
      problem = app.problems.sole

      expect(later_err(notices.first).problem).to eq(problem)
      expect(later_err(notices.last).problem).to eq(problem)
      expect(app.problems.count).to eq(1)
      expect(problem.reload.notices_count).to eq(2)
    end
  end

  context "when a group has no retained notices" do
    let(:groups) do
      [{
        "id" => "old", "resolved" => false, "noticeTotalCount" => 1234,
        "createdAt" => "2018-05-01T00:00:00Z", "lastNoticeAt" => "2019-01-15T08:00:00Z",
        "errors" => [{"type" => "KeyError", "message" => "key not found: :x",
                      "backtrace" => [{"file" => "app/y.rb", "line" => 3, "function" => "fetch"}]}],
        "context" => {"environment" => "beta", "component" => "JobsController", "action" => "run"}
      }]
    end
    let(:notices) { [] }

    it "copies the group from its own record and counts it" do
      result = migration.run

      expect(result.groups_copied).to eq(1)
      problem = app.problems.sole
      expect(problem).to have_attributes(
        airbrake_group_id: "old", error_class: "KeyError", message: "key not found: :x",
        environment: "beta", where: "JobsController#run", notices_count: 1234
      )
      expect(problem.first_notice_at).to be_within(1.second).of(Time.parse("2018-05-01T00:00:00Z"))
      expect(problem.last_notice_at).to be_within(1.second).of(Time.parse("2019-01-15T08:00:00Z"))
    end

    it "matches a later notice to it and skips it on a rerun" do
      migration.run

      expect(later_err(groups.first).problem).to eq(app.problems.sole)
      expect(described_class.new(app: app, api: api).run.groups_skipped).to eq(1)
      expect(app.problems.count).to eq(1)
    end
  end

  it "keeps Airbrake's totals where the retained slice is smaller" do
    groups.first.merge!(
      "noticeTotalCount" => 100_000, "createdAt" => "2018-01-01T00:00:00Z", "lastNoticeAt" => "2019-03-01T12:00:00Z"
    )

    migration.run
    problem = app.problems.sole

    expect(problem.notices_count).to eq(100_000)
    expect(problem.first_notice_at).to be_within(1.second).of(Time.parse("2018-01-01T00:00:00Z"))
    expect(problem.last_notice_at).to be_within(1.second).of(Time.parse("2019-03-01T12:00:00Z"))
  end

  it "keeps each notice's whole context and its user" do
    notices.each do |raw|
      raw["context"].merge!(
        "$!" => {"request_id" => "req-1"}, "parent_backtrace" => ["a.rb:1"], "revision" => "abc123",
        "user" => {"id" => 7, "email" => "u@example.com"}
      )
    end

    migration.run
    copied = Notice.where(airbrake_notice_id: "n1").sole

    expect(copied.request["context"]).to include(
      "&#36;!" => {"request_id" => "req-1"}, "parent_backtrace" => ["a.rb:1"], "revision" => "abc123"
    )
    expect(copied.user_attributes).to eq("id" => 7, "email" => "u@example.com")
    expect(copied.revision).to eq("abc123")
  end

  it "marks a resolved Airbrake group resolved in Errbit" do
    groups.first["resolved"] = true

    migration.run

    expect(app.problems.sole.resolved).to be(true)
  end
end
