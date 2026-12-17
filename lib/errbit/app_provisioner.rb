# frozen_string_literal: true

require "json"

module Errbit
  # Turns the ERRBIT_APPS environment variable into the apps Errbit should have,
  # so a container starts configured with no setup UI. Applied on every boot and
  # idempotent: an app is matched by api_key, else by name, and updated, never
  # duplicated, so a rename in the UI or in ERRBIT_APPS updates the same app.
  class AppProvisioner
    def self.apply(raw)
      new(raw).apply
    end

    def initialize(raw)
      @raw = raw
    end

    # @return [Array<App>] the apps this run created or updated
    def apply
      return [] if @raw.nil? || @raw.strip.empty?

      attrs_list = JSON.parse(@raw)
      raise ArgumentError, "ERRBIT_APPS must be a JSON array of app objects" unless attrs_list.is_a?(Array)

      attrs_list.map { |attrs| provision(attrs) }
    end

    private

    def provision(attrs)
      raise ArgumentError, "each ERRBIT_APPS entry must be a JSON object" unless attrs.is_a?(Hash)

      name = attrs["name"].to_s
      raise ArgumentError, "every ERRBIT_APPS entry needs a name" if name.strip.empty?

      api_key = attrs["api_key"].presence
      app = (api_key && App.where(api_key: api_key).first) || App.find_or_initialize_by(name: name)
      app.name = name
      app.api_key = api_key if api_key
      app.notify_on_errs = attrs["notify_on_errs"] unless attrs["notify_on_errs"].nil?
      app.email_at_notices = attrs["email_at_notices"] if attrs["email_at_notices"].present?

      # VLO-2195: point the app's webhook at the Vanlo alert receiver, on a problem's
      # first notice; a recurrence after resolve still posts via problem_was_resolved.
      if (service = attrs["notification_service"]).is_a?(Hash)
        app.notification_service = NotificationServices::WebhookService.new(
          api_token: service["url"],
          notify_at_notices: Array(service["notify_at_notices"] || [1])
        )
      end

      Array(attrs["watchers"]).each do |email|
        next if app.watchers.any? { |watcher| watcher.email == email }

        app.watchers.build(email: email)
      end

      app.save!
      app
    end
  end
end
