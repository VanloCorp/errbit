# frozen_string_literal: true

module Errbit
  # Copies Airbrake's groups and retained notices into an Errbit app (VLO-2195).
  #
  # Every copied notice is fingerprinted with the app's own notice_fingerprinter and
  # its Err is kept on the group's problem, so a notice the backend sends afterwards
  # joins the migrated group instead of opening a new one beside it. Re-running is
  # safe: the source ids are stored on Problem and Notice, and a rerun only brings
  # the fingerprints of what exists up to date.
  class AirbrakeMigration
    Result = Struct.new(:groups_copied, :groups_skipped, :notices_copied, :notices_skipped,
      :groups_split, :groups_sharing) do
      def to_s
        "groups: #{groups_copied} copied, #{groups_skipped} skipped; " \
          "notices: #{notices_copied} copied, #{notices_skipped} skipped; " \
          "fingerprints: #{groups_split} groups split, #{groups_sharing} groups sharing a fingerprint"
      end
    end

    def initialize(app:, api:, logger: Rails.logger)
      @app = app
      @api = api
      @logger = logger
      @result = Result.new(groups_copied: 0, groups_skipped: 0, notices_copied: 0, notices_skipped: 0,
        groups_split: 0, groups_sharing: 0)
    end

    def run
      @api.groups.each { |group| migrate_group(group) }
      @result
    end

    private

    def migrate_group(group)
      group_id = group["id"].to_s
      problem = @app.problems.where(airbrake_group_id: group_id).first
      @result.groups_skipped += 1 if problem
      created = problem.nil?

      fingerprints = Set.new
      # Streamed page by page: a group's retained notices are never held in memory at once.
      @api.notices(group_id) do |raw|
        problem ||= create_problem(group_id, Array(raw["errors"]).any? ? raw : group)
        fingerprints << migrate_notice(problem, raw)
      end
      # A group past retention has no notices: its own record carries the error.
      problem ||= create_problem(group_id, group)
      @result.groups_copied += 1 if created
      fingerprints << register_group_fingerprint(problem, group) if fingerprints.empty?
      count_grouping(problem, group_id, fingerprints)

      problem.recache
      apply_group_totals(problem, group)
      problem.update!(resolved: true) if truthy?(group["resolved"]) && !problem.resolved?
    end

    def create_problem(group_id, source)
      attrs = @api.map_notice(source)
      backtrace = Backtrace.find_or_create(attrs[:backtrace])
      notice = build_notice(attrs, backtrace)
      fingerprint = fingerprint_for(notice, backtrace)

      # A problem a live notice opened becomes the group's; another group's problem never does.
      existing_err = app_err(fingerprint)
      if existing_err && existing_err.problem.airbrake_group_id.blank?
        existing_err.problem.update!(airbrake_group_id: group_id)
        return existing_err.problem
      end

      problem = @app.problems.create!(
        error_class: attrs[:error_class],
        environment: attrs[:environment],
        message: attrs[:message],
        where: notice.where,
        app_name: @app.name,
        airbrake_group_id: group_id
      )
      # A notice needs an Err; where another group holds the fingerprint, this one matches nothing.
      problem.errs.create!(fingerprint: existing_err ? "airbrake-group-#{group_id}" : fingerprint)
      problem
    end

    # @return [String] the notice's fingerprint, also when the notice was copied before
    def migrate_notice(problem, raw)
      attrs = @api.map_notice(raw)
      airbrake_id = attrs[:airbrake_id]
      backtrace = Backtrace.find_or_create(attrs[:backtrace])
      notice = build_notice(attrs, backtrace)
      fingerprint = fingerprint_for(notice, backtrace)
      err = err_for(problem, fingerprint)

      if Notice.where(airbrake_notice_id: airbrake_id).exists?
        @result.notices_skipped += 1
        return fingerprint
      end

      notice.err = err
      notice.airbrake_notice_id = airbrake_id
      notice.save!
      # Mongoid stamps created_at on insert; the migration keeps the original time
      # so first/last seen and the history read as they did in Airbrake.
      notice.set(created_at: attrs[:created_at]) if attrs[:created_at]
      @result.notices_copied += 1
      fingerprint
    end

    def register_group_fingerprint(problem, group)
      attrs = @api.map_notice(group)
      backtrace = Backtrace.find_or_create(attrs[:backtrace])
      fingerprint = fingerprint_for(build_notice(attrs, backtrace), backtrace)
      err_for(problem, fingerprint)
      fingerprint
    end

    def count_grouping(problem, group_id, fingerprints)
      if fingerprints.many?
        @result.groups_split += 1
        @logger.info("Airbrake group #{group_id} is split: #{fingerprints.size} fingerprints")
      end

      own = problem.errs.where(:fingerprint.in => fingerprints.to_a).distinct(:fingerprint)
      return if own.size == fingerprints.size

      @result.groups_sharing += 1
      @logger.info("Airbrake group #{group_id} shares a fingerprint with another problem")
    end

    # Each variant of the group gets an Err on its problem, so a later notice with the
    # same fingerprint finds it. A fingerprint another group already holds stays there.
    def err_for(problem, fingerprint)
      problem.errs.where(fingerprint: fingerprint).first ||
        (app_err(fingerprint) ? problem.errs.first : problem.errs.create!(fingerprint: fingerprint))
    end

    def app_err(fingerprint)
      Err.where(:fingerprint => fingerprint, :problem_id.in => @app.problems.pluck(:_id)).first
    end

    # The retained slice undercounts an old group: Airbrake's own totals win where larger.
    def apply_group_totals(problem, group)
      sliced = problem.notices_count.to_i.positive?
      total = group["noticeTotalCount"].to_i
      last = parse_time(group["lastNoticeAt"])
      first = parse_time(group["createdAt"]) || (sliced ? nil : last)

      updates = {}
      updates[:notices_count] = total if total > problem.notices_count.to_i
      updates[:first_notice_at] = first if first && (!sliced || first < problem.first_notice_at)
      updates[:last_notice_at] = last if last && (!sliced || last > problem.last_notice_at)
      problem.update!(updates) if updates.any?
    end

    def fingerprint_for(notice, backtrace)
      @app.notice_fingerprinter.generate(@app.api_key, notice, backtrace)
    end

    def build_notice(attrs, backtrace)
      Notice.new(
        app: @app,
        message: attrs[:message],
        error_class: attrs[:error_class],
        backtrace: backtrace,
        request: attrs[:request],
        server_environment: attrs[:server_environment],
        notifier: attrs[:notifier],
        user_attributes: attrs[:user_attributes],
        revision: attrs[:revision]
      )
    end

    def parse_time(value)
      value.present? ? Time.parse(value.to_s) : nil
    end

    def truthy?(value)
      value == true || value.to_s == "true"
    end
  end
end
