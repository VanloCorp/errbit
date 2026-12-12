# frozen_string_literal: true

module SortHelper
  def link_for_sort(name, field = nil)
    field ||= name.underscore
    current = (params_sort == field)
    order = (current && (params_order == "asc")) ? "desc" : "asc"
    query = {sort: field, order: order}
    [:status, :environment, :search, :all_errs].each do |key|
      query[key] = params[key] if params[key].present?
    end
    url = request.path + "?#{query.to_query}"
    options = {}
    options[:class] = "current #{order}" if current

    link_to(name, url, options)
  end
end
