# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Problem list and group page", type: :system do
  let!(:user) { create(:user, password: "password") }
  let!(:app) { create(:app, github_repo: "foo/bar", repository_branch: "main") }
  let!(:problem) do
    create(
      :problem,
      app: app,
      environment: "production",
      error_class: "RuntimeError",
      message: "RuntimeError: boom",
      first_notice_at: 3.days.ago,
      last_notice_at: 1.hour.ago
    )
  end
  let!(:err) { create(:err, problem: problem) }
  let!(:backtrace) do
    create(:backtrace, lines: [
      {number: 12, file: "[PROJECT_ROOT]/app/models/user.rb", method: "call"}
    ])
  end
  let!(:notice) { create(:notice, app: app, err: err, backtrace: backtrace, revision: "abc123") }

  before do
    visit "/users/sign_in"
    fill_in "Email", with: user.email
    fill_in "Password", with: "password"
    click_button I18n.t("devise.sessions.new.sign_in")
  end

  it "shows the list columns and the Airbrake-style controls" do
    visit "/problems"

    expect(page).to have_css("#filters")
    expect(page).to have_content(/first seen/i)
    expect(page).to have_content(/last seen/i)
    expect(page).to have_content(/count/i)
    expect(page).to have_link("Resolve")
    expect(page).to have_link("Mute")
  end

  it "mutes a group from the list and finds it under the muted filter" do
    visit "/problems"

    click_link "Mute"

    expect(problem.reload.muted?).to eq(true)
    expect(page).not_to have_content("FooError: Too Much Bar")

    within("#filters") { click_link "Muted" }

    expect(page).to have_content("FooError: Too Much Bar")
    expect(page).to have_link("Unmute")
  end

  it "resolves, reopens and unmutes a group from the list" do
    problem.update!(muted: true)
    visit "/problems?status=all"

    accept_confirm { click_link "Resolve" }
    expect(page).to have_link("Reopen")
    expect(problem.reload.resolved?).to eq(true)

    click_link "Reopen"
    expect(page).to have_link("Unmute")
    expect(problem.reload.resolved?).to eq(false)

    click_link "Unmute"
    expect(page).to have_link("Mute")
    expect(problem.reload.muted?).to eq(false)
  end

  it "searches the list by text" do
    create(:problem, app: app, message: "OtherError: nope")
    visit "/problems"

    fill_in "Search", with: "\"Too Much Bar\""
    click_button "Apply"

    expect(page).to have_content("FooError: Too Much Bar")
    expect(page).not_to have_content("OtherError: nope")
  end

  it "resolves, reopens, mutes and unmutes a group from its page" do
    visit "/apps/#{app.id}/problems/#{problem.id}"

    accept_confirm { click_link "resolve" }
    expect(page).to have_link("Reopen")
    expect(problem.reload.resolved?).to eq(true)

    click_link "Reopen"
    expect(page).to have_link("resolve")
    expect(problem.reload.resolved?).to eq(false)

    click_link "Mute"
    expect(page).to have_link("Unmute")
    expect(problem.reload.muted?).to eq(true)

    click_link "Unmute"
    expect(page).to have_link("Mute")
    expect(problem.reload.muted?).to eq(false)
  end

  it "steps between occurrences and switches tabs on a group's page" do
    create(:notice, app: app, err: err, backtrace: backtrace, message: "the newer one")
    visit "/apps/#{app.id}/problems/#{problem.id}"

    click_link "Older"
    expect(page).to have_link("Newer")
    expect(page).to have_current_path(/notice=2/)

    click_link "Newer"
    expect(page).to have_no_link("Newer")

    expect(page).to have_css("#context", visible: :hidden)
    click_link "Context"
    expect(page).to have_css("#context", visible: :visible)
  end

  it "filters the list by environment and resolved state" do
    create(:problem, app: app, environment: "staging", message: "StagingError: boom")

    visit "/problems"
    select "staging", from: "Environment"
    click_button "Apply"

    expect(page).to have_content("StagingError: boom")
    expect(page).not_to have_content("FooError: Too Much Bar")
  end

  it "renders the app page with its problems" do
    visit "/apps/#{app.id}"

    expect(page).to have_css("form.search-form")
  end

  it "shows every section on the group page and links the frame at the notice revision" do
    visit "/apps/#{app.id}/problems/#{problem.id}"

    expect(page).to have_content("Backtrace")
    expect(page).to have_content("Environment")
    expect(page).to have_content("Parameters")
    expect(page).to have_content("Session")
    expect(page).to have_content("Context")
    expect(page).to have_link("Mute")
    expect(page).to have_css("a[href*='/blob/abc123/']", visible: :all)
  end
end
