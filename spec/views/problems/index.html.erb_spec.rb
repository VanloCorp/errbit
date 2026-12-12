# frozen_string_literal: true

require "rails_helper"

RSpec.describe "problems/index.html.erb", type: :view do
  let(:problem_1) { create(:problem) }

  let(:problem_2) { create(:problem, app: problem_1.app) }

  before do
    allow(view).to receive(:selected_problems).and_return([])
    allow(view).to receive(:environments).and_return([])
    allow(view).to receive(:problems).and_return(
      Kaminari.paginate_array([problem_1, problem_2]).page(1).per(10)
    )
    allow(view).to receive(:params_sort).and_return("last_notice_at")
    allow(view).to receive(:params_order).and_return("asc")

    allow(controller).to receive(:current_user).and_return(create(:user))
  end

  describe "with problem" do
    before { problem_1 && problem_2 }

    it "should works" do
      render

      expect(rendered).to have_selector("div#problem_table.problem_table")
    end
  end

  describe "filters" do
    it "renders the status and environment filters" do
      render

      expect(rendered).to have_selector("#filters")
      expect(rendered).to have_link("Muted")
      expect(rendered).to have_select("Environment")
      expect(rendered).to have_field("Search")
      expect(view.content_for(:title)).to match "Errors"
    end

    it "starts a status link at the first page and keeps the other filters" do
      controller.request.query_string = "page=5&environment=production"

      render

      expect(rendered).to have_link("Muted", href: "/problems?environment=production&status=muted")
    end
  end
end
