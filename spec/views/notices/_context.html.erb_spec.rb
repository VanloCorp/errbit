# frozen_string_literal: true

require "rails_helper"

RSpec.describe "notices/_context.html.erb", type: :view do
  it "shows keys the notice escaped on save as they were sent" do
    notice = create(:notice, request: {"context" => {"$!" => {"user.id" => 1}, "revision" => "abc"}})

    render "notices/context", context: notice.reload.request["context"]

    expect(notice.request["context"].keys).to include("&#36;!")
    expect(rendered).to include("&quot;$!&quot;", "&quot;user.id&quot;")
    expect(rendered).not_to include("&amp;#36;")
  end

  it "says so when the notice has no context" do
    render "notices/context", context: nil

    expect(rendered).to include(I18n.t("notices.context.no_context"))
  end
end
