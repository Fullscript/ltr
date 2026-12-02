# frozen_string_literal: true

RSpec.shared_context "per_query_label_rows" do
  def rows_for(values_by_qid)
    rows = values_by_qid.flat_map do |qid, values|
      values.each_with_index.map { |raw_label, index| { qid: qid, raw_label: raw_label, product_id: "#{qid}-#{index}" } }
    end
    Ltr::Data::RowStore.from_rows(rows)
  end
end
