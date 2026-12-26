# frozen_string_literal: true

require "rails_helper"

RSpec.describe Errbit::AirbrakeGrouping do
  describe ".message_pattern" do
    # Two messages of one Airbrake group, then their pattern.
    [
      ["the values of a Postgres key",
        "DETAIL:  Key (parent_id, kind)=(30030236, refund_credit) already exists.",
        "DETAIL:  Key (parent_id, kind)=(7, label) already exists.",
        "DETAIL: Key (parent_id, kind)={} already exists."],
      ["a UUID",
        "Order 3f2b8c1e-9a4d-4e6f-8b7a-1c2d3e4f5a6b is closed",
        "Order a81bc81b-dead-4e5d-abff-90865d1e13b1 is closed",
        "Order {} is closed"],
      ["a number", "Couldn't find User with 'id'=7", "Couldn't find User with 'id'=1234", "Couldn't find User with 'id'={}"],
      ["an amount", "Charge of 12 failed", "Charge of 1,250.75 failed", "Charge of {} failed"],
      ["a list of ids", "Missing ids: 1, 2, 3 in batch", "Missing ids: 9 in batch", "Missing ids: {} in batch"],
      ["a key=value pair", 'User not found email="a b@x.io" plan=pro', "User not found email=c plan=free",
        "User not found email={} plan={}"],
      ["nested JSON", 'Bad reply {"a":{"b":"x"},"c":[1]} from API', 'Bad reply {"a":null} from API', "Bad reply {} from API"],
      ["JSON without its end", 'Bad reply {"a":{"b":"x"', 'Bad reply {"a":"yy', "Bad reply {}"],
      ["a URL", "GET https://x.io/a?b=c failed", "GET https://y.io/d failed", "GET {} failed"],
      ["an email address", "No account for a.b@x.io here", "No account for c@y.co.uk here", "No account for {} here"],
      ["a quoted phrase", 'No city "New York" found', 'No city "Los Angeles" found', "No city {} found"],
      ["the state of an inspected object", "Bad #<User:0x007fa2b33d9458>", 'Bad #<User id: 7, name: "Al">', "Bad #<User>"]
    ].each do |data, first, second, pattern|
      it "replaces #{data}" do
        expect([first, second].map { |message| described_class.message_pattern(message) }).to eq([pattern, pattern])
      end
    end

    it "keeps the names of a method, a constant and a constraint" do
      [
        "undefined method 'total' for an instance of Billing::Order",
        'violates unique constraint "index_orders_on_key"'
      ].each { |message| expect(described_class.message_pattern(message)).to eq(message) }
    end

    it "gives one pattern to two long messages that the length limit cuts at different words" do
      patterns = ["1", "123456789"].map do |id|
        message = "Order #{id} failed: #{"some long explanation " * 60}"
        described_class.message_pattern(Notice.new(message: message).message)
      end

      expect(patterns.uniq.size).to eq(1)
    end

    it "returns an empty pattern for a missing message" do
      expect(described_class.message_pattern(nil)).to eq("")
    end
  end

  describe ".top_file" do
    {
      "/GEM_ROOT/gems/timeout-0.6.1/lib/timeout.rb" => "timeout/lib/timeout.rb",
      "/GEM_ROOT/gems/nokogiri-1.16.0-x86_64-linux-gnu/lib/nokogiri.rb" => "nokogiri/lib/nokogiri.rb",
      "/GEM_ROOT/gems/aws-sdk-s3-1.2.3/lib/s3.rb" => "aws-sdk-s3/lib/s3.rb",
      "/GEM_ROOT/bundler/gems/easypost-0a1b2c3d4e5f/lib/easypost.rb" => "easypost/lib/easypost.rb",
      "/PROJECT_ROOT/app/services/clients/cirro.rb" => "/PROJECT_ROOT/app/services/clients/cirro.rb"
    }.each do |file, expected|
      it "returns #{expected} for #{file}" do
        expect(described_class.top_file(build(:backtrace, lines: [{"file" => file}, {"file" => "z.rb"}]))).to eq(expected)
      end
    end

    it "returns nil without frames" do
      expect(described_class.top_file(build(:backtrace, lines: []))).to be_nil
    end
  end

  describe ".key" do
    let(:backtrace) { build(:backtrace, lines: [{file: "puma/cluster.rb"}]) }
    let(:notice) { build(:notice, error_class: "SignalException", message: "SIGTERM") }

    it "separates two groups with different top files" do
      other = build(:backtrace, lines: [{file: "puma/launcher.rb"}])

      expect(described_class.key(notice, backtrace)).not_to eq(described_class.key(notice, other))
    end

    it "separates two environments" do
      other = build(:notice, error_class: "SignalException", message: "SIGTERM",
        server_environment: {"environment-name" => "beta"})

      expect(described_class.key(notice, backtrace)).not_to eq(described_class.key(other, backtrace))
    end
  end
end
