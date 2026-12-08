# frozen_string_literal: true

module Errbit
  # Copies Airbrake's groups and retained notices into an Errbit app (VLO-2195).
  #
  # The fingerprint of the group's representative notice is computed with the app's
  # own notice_fingerprinter, so a notice the backend sends afterwards joins the
  # migrated group instead of opening a new one beside it. Re-running is safe: the
  # source ids are stored on Problem and Notice and skipped when they already exist.
  class AirbrakeMigration
    Result = Struct.new(:groups_copied, :groups_skipped, :notices_copied, :notices_skipped) do
      def to_s
        "groups: #{groups_copied} copied, #{groups_skipped} skipped; " \
          "notices: #{notices_copied} copied, #{notices_skipped} skipped"
      end
    end

    def initialize(app:, api:, logger: Rails.logger)
      @app = app
      @api = api
      @logger = logger
      @result = Result.new(groups_copied: 0, groups_skipped: 0, notices_copied: 0, notices_skipped: 0)
    end

    def run
      @api.groups.each { |group| migrate_group(group) }
      @result
    end

    private

    def migrate_group(group)
      group_id = group["id"].to_s
      notices = @api.notices(group_id).to_a
      problem = @app.problems.where(airbrake_group_id: group_id).first

      if problem
        @result.groups_skipped += 1
      else
        problem = create_problem(group_id, notices)
        @result.groups_copied += 1 if problem
      end
      return unless problem

      notices.each { |notice| migrate_notice(problem, notice) }
      problem.recache
      problem.update!(resolved: true) if truthy?(group["resolved"]) && !problem.resolved?
    end

    def create_problem(group_id, notices)
      representative = notices.find { |notice| Array(notice["errors"]).any? }
      unless representative
        @logger.warn("[errbit:migrate] group #{group_id} has no notices; skipped")
        return
      end

      attrs = @api.map_notice(representative)
      backtrace = Backtrace.find_or_create(attrs[:backtrace])
      notice = build_notice(attrs, backtrace)
      fingerprint = @app.notice_fingerprinter.generate(@app.api_key, notice, backtrace)

      existing_err = err_for(fingerprint)
      if existing_err
        problem = existing_err.problem
        problem.update!(airbrake_group_id: group_id) if problem.airbrake_group_id.blank?
        return problem
      end

      problem = @app.problems.create!(
        error_class: attrs[:error_class],
        environment: attrs[:environment],
        app_name: @app.name,
        airbrake_group_id: group_id
      )
      problem.errs.create!(fingerprint: fingerprint, problem_id: problem.id)
      problem
    end

    def migrate_notice(problem, raw)
      attrs = @api.map_notice(raw)
      airbrake_id = attrs[:airbrake_id]
      if Notice.where(airbrake_notice_id: airbrake_id).exists?
        @result.notices_skipped += 1
        return
      end

      backtrace = Backtrace.find_or_create(attrs[:backtrace])
      notice = Notice.create!(
        app: @app,
        err: problem.errs.first,
        message: attrs[:message],
        error_class: attrs[:error_class],
        backtrace: backtrace,
        request: attrs[:request],
        server_environment: attrs[:server_environment],
        notifier: attrs[:notifier],
        airbrake_notice_id: airbrake_id
      )
      # Mongoid stamps created_at on insert; the migration keeps the original time
      # so first/last seen and the history read as they did in Airbrake.
      notice.set(created_at: attrs[:created_at]) if attrs[:created_at]
      @result.notices_copied += 1
    end

    def err_for(fingerprint)
      problem_ids = @app.problems.pluck(:_id)
      return if problem_ids.empty?

      Err.where(:fingerprint => fingerprint, :problem_id.in => problem_ids).first
    end

    def build_notice(attrs, backtrace)
      Notice.new(
        app: @app,
        message: attrs[:message],
        error_class: attrs[:error_class],
        backtrace: backtrace,
        request: attrs[:request],
        server_environment: attrs[:server_environment],
        notifier: attrs[:notifier]
      )
    end

    def truthy?(value)
      value == true || value.to_s == "true"
    end
  end
end
