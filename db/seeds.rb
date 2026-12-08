# frozen_string_literal: true

require "securerandom"

puts "Seeding database"
puts "-------------------------------"

# Create an initial Admin User
admin_username = ENV["ERRBIT_ADMIN_USER"] || "errbit"

def admin_email
  return "admin@example.com" if heroku_pr_review_app?

  ENV["ERRBIT_ADMIN_EMAIL"] || "errbit@#{Errbit::Config.host}"
end

def admin_pass
  return "demo-admin" if heroku_pr_review_app?

  @admin_pass ||= ENV["ERRBIT_ADMIN_PASSWORD"] || SecureRandom.urlsafe_base64(12)[0, 12]
end

def heroku_pr_review_app?
  app_name = ENV.fetch("HEROKU_APP_NAME", "")
  app_name.include?("errbit-deploy-pr-")
end

user = User.find_or_initialize_by(email: admin_email)
new_user = user.new_record?

if new_user
  puts "Creating an initial admin user:"
  puts "-- username: #{admin_username}" if Errbit::Config.user_has_username
  puts "-- email:    #{admin_email}"
  puts "-- password: #{admin_pass}"
  puts ""
  puts "Be sure to note down these credentials now!"
  puts "\nNOTE: DEMO instance, not for production use!" if heroku_pr_review_app?
else
  puts "Admin user #{admin_email} already exists; leaving its password unchanged."
end

user.name = "Errbit Admin"
# The image bootstraps on every start, so a password generated here must never
# overwrite the one the operator already wrote down. Set it only for a new user
# or when the environment supplies one.
if new_user || ENV["ERRBIT_ADMIN_PASSWORD"].present?
  user.password = admin_pass
  user.password_confirmation = admin_pass
end
user.username = admin_username if Errbit::Config.user_has_username
user.admin = true
user.save!

# Preconfigure the app(s), their API keys and notification settings from
# ERRBIT_APPS, a JSON array of objects. Idempotent: a second run updates the
# same app rather than creating a duplicate.
begin
  provisioned = Errbit::AppProvisioner.apply(ENV["ERRBIT_APPS"])
  provisioned.each do |app|
    puts "-- #{app.name}: api_key #{app.api_key}, watchers #{app.notification_recipients.join(", ")}"
  end
rescue ArgumentError, JSON::ParserError => e
  abort "ERRBIT_APPS: #{e.message}"
end
