# frozen_string_literal: true

require "rails_helper"

RSpec.describe "db/seeds.rb" do
  def run_seeds(password)
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("ERRBIT_ADMIN_EMAIL").and_return("admin@example.com")
    allow(ENV).to receive(:[]).with("ERRBIT_ADMIN_PASSWORD").and_return(password)
    allow($stdout).to receive(:puts)
    # seeds memoize the password on `main`; each real boot is a fresh process
    main = TOPLEVEL_BINDING.receiver
    main.remove_instance_variable(:@admin_pass) if main.instance_variable_defined?(:@admin_pass)
    load Rails.root.join("db/seeds.rb")
  end

  it "leaves the stored hash alone when ERRBIT_ADMIN_PASSWORD is unchanged" do
    run_seeds("first-password")
    hash = User.find_by(email: "admin@example.com").encrypted_password

    run_seeds("first-password")

    expect(User.find_by(email: "admin@example.com").encrypted_password).to eq(hash)
  end

  it "applies a changed ERRBIT_ADMIN_PASSWORD on the next boot" do
    run_seeds("first-password")
    run_seeds("second-password")

    expect(User.find_by(email: "admin@example.com").valid_password?("second-password")).to be(true)
  end
end
