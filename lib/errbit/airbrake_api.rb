# frozen_string_literal: true

require "json"
require "time"
require "httparty"

module Errbit
  # Reads the Airbrake v4 API for the history migration (VLO-2195). Groups and a
  # group's notices are paginated with `page`/`limit`; a notice is mapped to the
  # same shape Errbit's own v3 parser produces, so the fingerprinter groups a
  # migrated record with a later notice from the same code path.
  class AirbrakeApi
    class Error < StandardError; end

    PAGE_SIZE = 100

    def self.from_env(env = ENV)
      token = env["AIRBRAKE_API_TOKEN"].to_s
      project_id = env["AIRBRAKE_PROJECT_ID"].to_s
      raise Error, "AIRBRAKE_API_TOKEN and AIRBRAKE_PROJECT_ID must be set" if token.blank? || project_id.blank?

      new(base_url: env.fetch("AIRBRAKE_API_URL", "https://api.airbrake.io"),
        token: token, project_id: project_id)
    end

    def initialize(base_url:, token:, project_id:, http: HTTParty, page_size: PAGE_SIZE)
      @base_url = base_url.to_s.chomp("/")
      @token = token
      @project_id = project_id
      @http = http
      @page_size = page_size
    end

    def groups(&block)
      return enum_for(:groups) unless block

      each_page("groups", "groups", &block)
    end

    def notices(group_id, &block)
      return enum_for(:notices, group_id) unless block

      each_page("groups/#{group_id}/notices", "notices", &block)
    end

    def map_notice(raw)
      primary = Array(raw["errors"]).first || {}
      context = raw["context"] || {}
      environment = context["environment"].presence || "production"

      {
        airbrake_id: raw["id"].to_s,
        error_class: primary["type"],
        message: primary["message"],
        environment: environment,
        # Symbol keys, exactly as ::AirbrakeApi::V3::NoticeParser writes them: the
        # backtrace fingerprint hashes the array's own string form.
        backtrace: Array(primary["backtrace"]).map do |frame|
          {method: frame["function"], file: frame["file"], number: frame["line"], column: frame["column"]}
        end,
        request: {
          "cgi-data" => raw["environment"] || {},
          "session" => raw["session"],
          "params" => raw["params"],
          "url" => context["url"],
          "component" => context["component"],
          "action" => context["action"],
          # Whole, as the v3 parser stores it: the $! block, parent_backtrace and revision ride here.
          "context" => context
        },
        server_environment: {
          "environment-name" => environment,
          "hostname" => context["hostname"],
          "project-root" => context["rootDirectory"],
          "app-version" => context["version"]
        }.compact,
        user_attributes: user_attributes(context),
        revision: context["revision"],
        notifier: context["notifier"] || {"name" => "airbrake"},
        created_at: parse_time(raw["createdAt"])
      }
    end

    private

    # Same rule as ::AirbrakeApi::V3::NoticeParser#user_attributes.
    def user_attributes(context)
      user = context["user"]
      return user.is_a?(Hash) ? user : {user: user} if user

      {
        "id" => context["userId"],
        "name" => context["userName"],
        "email" => context["userEmail"],
        "username" => context["userUsername"]
      }.compact
    end

    def each_page(path, key)
      page = 1
      loop do
        body = get(path, page)
        list = Array(body[key])
        list.each { |item| yield item }
        break if list.size < @page_size
        break if body["count"] && page * @page_size >= body["count"].to_i

        page += 1
      end
    end

    def get(path, page)
      response = @http.get(
        "#{@base_url}/api/v4/projects/#{@project_id}/#{path}",
        headers: {"Authorization" => "Bearer #{@token}"},
        query: {limit: @page_size, page: page}
      )
      unless response.code.to_i == 200
        raise Error, "Airbrake API #{path} answered #{response.code}"
      end

      JSON.parse(response.body)
    end

    def parse_time(value)
      value.present? ? Time.parse(value) : nil
    end
  end
end
