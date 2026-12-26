# frozen_string_literal: true

require "rails_helper"

RSpec.describe Users::OmniauthCallbacksController, type: :controller do
  def stub_env_for_github_omniauth(login, token = nil, email = "user@example.com")
    # This a Devise specific thing for functional tests. See https://github.com/plataformatec/devise/issues/closed#issue/608
    request.env["devise.mapping"] = Devise.mappings[:user]
    request.env["omniauth.auth"] = Hashie::Mash.new(
      provider: "github",
      extra: {raw_info: {login: login, email: email}},
      credentials: {token: token}
    )
  end

  def stub_client_for_github_omniauth(emails = [])
    mock_gh_client = double
    expect(mock_gh_client).to receive(:organizations) { [OpenStruct.new(id: 42), OpenStruct.new(id: 43)] }
    expect(mock_gh_client).to receive(:api_endpoint=)
    allow(mock_gh_client).to receive(:emails) { emails }
    expect(Octokit::Client).to receive(:new) { mock_gh_client }
  end

  context "Linking a GitHub account to a signed in user" do
    before do
      sign_in @user = create(:user)
    end

    it "should show an error if another user already has that GitHub login" do
      create(:user, github_login: "existing_user")
      stub_env_for_github_omniauth("existing_user")
      get :github

      expect(request.flash[:error]).to include("already registered")
      expect(response).to redirect_to(user_path(@user))
    end

    it "should link an authorized GitHub account" do
      stub_env_for_github_omniauth("new_user")
      get :github

      expect(request.flash[:success]).to include("Successfully linked")
      expect(response).to redirect_to(user_path(@user))
    end
  end

  context "Creating a new user via GitHub authentication" do
    before do
      Errbit::Config.github_org_id = 42
    end

    after do
      Errbit::Config.github_org_id = nil
    end

    context "User has valid emails defined" do
      it "should log in the user" do
        stub_env_for_github_omniauth("new_user_with_no_profile_email", nil, nil)
        stub_client_for_github_omniauth([OpenStruct.new(email: "user@example.com", primary: true)])

        get :github

        expect(request.flash[:success]).to include("Successfully authenticated from GitHub account")
        expect(response).to redirect_to(root_path)
      end
    end

    context "User has no email defined" do
      it "should return an error" do
        stub_env_for_github_omniauth("new_user_with_no_profile_email", nil, nil)
        stub_client_for_github_omniauth

        get :github

        expect(request.flash[:error]).to include("Could not retrieve user's email from GitHub")
        expect(response).to redirect_to(user_session_path)
      end
    end
  end

  context "Signing in an existing GitHub user when an org is required" do
    before do
      Errbit::Config.github_org_id = 42
      create(:user, github_login: "existing_user")
      stub_env_for_github_omniauth("existing_user", "token")
    end

    after do
      Errbit::Config.github_org_id = nil
    end

    def stub_orgs(&block)
      client = double
      allow(client).to receive(:api_endpoint=)
      allow(client).to receive(:organizations, &block)
      allow(Octokit::Client).to receive(:new) { client }
    end

    it "signs in a member of the org" do
      stub_orgs { [OpenStruct.new(id: 42)] }

      get :github

      expect(request.flash[:success]).to include("Successfully authenticated")
      expect(response).to redirect_to(root_path)
      expect(controller.current_user).to be_present
    end

    it "refuses a user who is no longer a member of the org" do
      stub_orgs { [OpenStruct.new(id: 43)] }

      get :github

      expect(request.flash[:error]).to include("not a member of the required organization")
      expect(response).to redirect_to(new_user_session_path)
      expect(controller.current_user).to be_nil
    end

    it "refuses when GitHub will not list the user's orgs" do
      stub_orgs { raise Octokit::Forbidden }

      get :github

      expect(request.flash[:error]).to include("not a member of the required organization")
      expect(controller.current_user).to be_nil
    end
  end

  def stub_env_for_google_omniauth(login, _ = nil)
    # This a Devise specific thing for functional tests. See https://github.com/plataformatec/devise/issues/closed#issue/608
    request.env["devise.mapping"] = Devise.mappings[:user]
    request.env["omniauth.auth"] = Hashie::Mash.new(
      credentials: {
        provider: "google_oauth2"
      },
      info: {email: "#{login}@example.com", name: "John Smith"},
      uid: login
    )
  end

  context "Linking a Google account to a signed in user" do
    before do
      sign_in @user = create(:user)
    end

    it "should show an error if another user already has that google login" do
      create(:user, google_uid: "111111111111111111111")
      stub_env_for_google_omniauth("111111111111111111111")
      get :google_oauth2

      expect(request.flash[:error]).to include("already registered")
      expect(response).to redirect_to(user_path(@user))
    end

    it "should link an authorized Google account" do
      stub_env_for_google_omniauth("111111111111111111112")
      get :google_oauth2

      expect(request.flash[:success]).to include("Successfully linked")
      expect(response).to redirect_to(user_path(@user))
    end
  end

  # See spec/acceptance/sign_in_with_github_spec.rb for 'Signing in with GitHub' integration tests.
end
