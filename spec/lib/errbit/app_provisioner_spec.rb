# frozen_string_literal: true

require "rails_helper"

RSpec.describe Errbit::AppProvisioner do
  describe ".apply" do
    it "does nothing when ERRBIT_APPS is blank" do
      expect { described_class.apply(nil) }.not_to change(App, :count)
      expect { described_class.apply("  ") }.not_to change(App, :count)
    end

    it "creates an app with its api key, notification settings and watchers" do
      allow(Errbit::Config).to receive(:per_app_email_at_notices).and_return(true)

      spec = [{
        "name" => "Vanlo",
        "api_key" => "secret-key",
        "notify_on_errs" => false,
        "email_at_notices" => [1, 10],
        "watchers" => ["ops@example.com"]
      }].to_json

      app = described_class.apply(spec).first

      expect(app).to be_persisted
      expect(app.name).to eq("Vanlo")
      expect(app.api_key).to eq("secret-key")
      expect(app.notify_on_errs).to be(false)
      expect(app.email_at_notices).to eq([1, 10])
      expect(app.watchers.map(&:email)).to eq(["ops@example.com"])
    end

    it "configures the webhook notification service from the environment" do
      allow(Errbit::Config).to receive(:per_app_notify_at_notices).and_return(true)

      spec = [{
        "name" => "Vanlo",
        "api_key" => "secret-key",
        "notification_service" => {
          "url" => "https://beta.vanlo.com/airbrake_events?token=whsec",
          "notify_at_notices" => [0]
        }
      }].to_json

      app = described_class.apply(spec).first

      expect(app.notification_service).to be_a(NotificationServices::WebhookService)
      expect(app.notification_service.api_token).to eq("https://beta.vanlo.com/airbrake_events?token=whsec")
      expect(app.notification_service.notify_at_notices).to eq([0])
    end

    it "posts the webhook on a problem's first notice when notify_at_notices is omitted" do
      allow(Errbit::Config).to receive(:per_app_notify_at_notices).and_return(true)

      spec = [{
        "name" => "Vanlo",
        "notification_service" => {"url" => "https://beta.vanlo.com/airbrake_events?token=whsec"}
      }].to_json

      app = described_class.apply(spec).first

      expect(app.notification_service.notify_at_notices).to eq([1])
    end

    it "updates the same app on a second run instead of duplicating it" do
      described_class.apply([{
        "name" => "Vanlo",
        "api_key" => "key-1",
        "watchers" => ["a@example.com"]
      }].to_json)

      updated = [{
        "name" => "Vanlo",
        "api_key" => "key-2",
        "watchers" => ["a@example.com", "b@example.com"]
      }].to_json

      expect { described_class.apply(updated) }.not_to change(App, :count)

      app = App.find_by(name: "Vanlo")
      expect(app.api_key).to eq("key-2")
      expect(app.watchers.map(&:email)).to contain_exactly("a@example.com", "b@example.com")
    end

    it "keeps updating an app renamed in the UI, matched by its api key" do
      spec = [{"name" => "Vanlo", "api_key" => "stable-key", "watchers" => ["a@example.com"]}].to_json
      described_class.apply(spec)
      App.find_by(name: "Vanlo").update!(name: "Renamed in UI")

      expect { described_class.apply(spec) }.not_to change(App, :count)
      expect(App.find_by(api_key: "stable-key").name).to eq("Vanlo")
    end

    it "renames the app when an entry's name changes but its api key stays" do
      described_class.apply([{"name" => "Old", "api_key" => "stable-key"}].to_json)

      expect { described_class.apply([{"name" => "New", "api_key" => "stable-key"}].to_json) }
        .not_to change(App, :count)
      expect(App.find_by(api_key: "stable-key").name).to eq("New")
    end

    it "refuses a value that is not a JSON array" do
      expect { described_class.apply("{}") }.to raise_error(ArgumentError, /JSON array/)
    end

    it "refuses an entry without a name" do
      expect { described_class.apply([{"api_key" => "k"}].to_json) }
        .to raise_error(ArgumentError, /needs a name/)
    end

    it "refuses an entry that is not an object" do
      expect { described_class.apply([nil].to_json) }
        .to raise_error(ArgumentError, /must be a JSON object/)
    end
  end
end
