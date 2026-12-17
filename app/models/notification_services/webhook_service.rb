# frozen_string_literal: true

module NotificationServices
  class WebhookService < NotificationService
    LABEL = "webhook"
    # Posted inline from notice intake, so a slow receiver must not hold the request thread.
    TIMEOUT = 3
    FIELDS = [
      [:api_token, {
        placeholder: "URL to receive a POST request when an error occurs",
        label: "URL"
      }]
    ]

    def check_params
      return if !FIELDS.detect { |f| self[f[0]].blank? }

      errors.add(:base, "You must specify the URL")
    end

    def message_for_webhook(problem)
      {
        problem: {url: problem.url}.merge!(problem.as_json)
      }
    end

    def create_notification(problem)
      HTTParty.post(api_token, headers: {"Content-Type" => "application/json", "User-Agent" => "Errbit"}, body: message_for_webhook(problem).to_json, timeout: TIMEOUT)
    end
  end
end
