# frozen_string_literal: true

module NoticesHelper
  # @deprecated Remove it later
  def notice_atom_summary(notice)
    render "notices/atom_entry", notice: notice
  end

  # Reverses Notice#sanitize's key escaping for display, so the backend's `$!` block reads as itself.
  def unsanitized_keys(value)
    case value
    when Hash
      value.to_h { |k, v| [k.is_a?(String) ? k.sub(/\A&#36;/, "$").gsub("&#46;", ".") : k, unsanitized_keys(v)] }
    when Array then value.map { |v| unsanitized_keys(v) }
    else value
    end
  end
end
