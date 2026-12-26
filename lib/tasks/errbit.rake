# frozen_string_literal: true

namespace :errbit do
  desc "Copy Airbrake groups and their retained notices into Errbit (VLO-2195)"
  task migrate_airbrake: :environment do
    app = App.find_by!(name: ENV.fetch("ERRBIT_APP_NAME", "Vanlo"))
    api = Errbit::AirbrakeApi.from_env
    result = Errbit::AirbrakeMigration.new(app: app, api: api).run
    puts result
  end
end
