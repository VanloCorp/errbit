# frozen_string_literal: true

module Errbit
  # The values Airbrake groups a notice by: error class, message without its data,
  # the top frame's file and the environment. (VLO-2195)
  module AirbrakeGrouping
    PLACEHOLDER = "{}"
    # Notice cuts a message at 1,000 bytes, so a longer id moves its end. Only the start counts.
    PATTERN_LIMIT = 200

    # Applied in order: a structured value goes before the numbers inside it.
    MESSAGE_RULES = [
      # An inspected object: "#<User id: 7>" keeps its class.
      [/#<([A-Z]\w*(?:::[A-Z]\w*)*)[^>]*>/, '#<\1>'],
      # JSON or an inspected Hash, also one the length limit left open.
      [/(?<braces>\{(?:[^{}]++|\g<braces>)*+\})/, PLACEHOLDER],
      [/\{(?!\}).*\z/m, PLACEHOLDER],
      # Postgres: "Key (parent_id, kind)=(30030236, refund_credit) already exists."
      [/(\([^()\n]*\)=)\(.*\)/, "\\1#{PLACEHOLDER}"],
      [%r{\b[a-z][a-z0-9+.-]*://[^\s"'<>]+}i, PLACEHOLDER],
      [/[\w.+-]+@[\w-]+(?:\.[\w-]+)+/, PLACEHOLDER],
      # key=value, "key"="some value"
      [/(\b[a-z_][\w.]*["']?=)(?:"[^"]*"|'[^']*'|[^\s=,;&"'(){}]+)/i, "\\1#{PLACEHOLDER}"],
      # A quoted phrase is data; one quoted word may name a relation, a method or a constraint.
      [/"[^"\n]*[^\w".:][^"\n]*"/, PLACEHOLDER],
      # Numbers, UUIDs, times, amounts and ids that mix letters with digits.
      [/(?<![\w-])[\w-]*\d(?:[\w-]|[.:,+](?=\w))*/, PLACEHOLDER],
      # A list of ids counts as one value, whatever its length.
      [/\{\}(?:,\s*\{\})+/, PLACEHOLDER]
    ].freeze

    GEM_DIRECTORY = %r{\A.*/gems/([^/]+?)-(?:\d[^/]*|\h{7,40})/}

    def self.key(notice, backtrace)
      [notice.error_class, message_pattern(notice.message), top_file(backtrace), notice.environment_name]
    end

    def self.message_pattern(message)
      MESSAGE_RULES.reduce(message.to_s) { |text, (rule, value)| text.gsub(rule, value) }
        .squish.first(PATTERN_LIMIT)
    end

    # "/GEM_ROOT/gems/timeout-0.6.1/lib/timeout.rb" is "timeout/lib/timeout.rb".
    def self.top_file(backtrace)
      frame = backtrace&.lines&.first
      return unless frame

      frame.with_indifferent_access[:file].to_s.sub(GEM_DIRECTORY, '\1/')
    end
  end
end
