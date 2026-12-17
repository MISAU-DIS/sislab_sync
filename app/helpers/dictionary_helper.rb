# frozen_string_literal: true

module DictionaryHelper
  # A decimal column as a person would type it: 13.5, not 0.135e2, and 12, not
  # 12.0 — the form shows back exactly what the range means.
  def plain_number(value)
    return value unless value.is_a?(BigDecimal)

    value.to_s("F").delete_suffix(".0")
  end

  # A client system's code as a person reads it: "Código rápido 70", "id mLab 111",
  # with a merged code marked as one.
  def external_code_label(system, code, merged: false)
    label = "#{t("dictionary.systems.#{system}", default: system)} #{code}"
    merged ? "#{label} (#{t('dictionary.merged')})" : label
  end

  # Why a search found an entry: the code it matched, named by where it comes
  # from, or the name.
  def search_reason_label(reason)
    case reason.kind
    when "external" then external_code_label(reason.system, reason.code, merged: reason.merged)
    when "national_code" then reason.code
    when "moh_code" then "#{t('dictionary.fields.moh_code')} #{reason.code}"
    when "loinc_code" then "#{t('dictionary.columns.loinc')} #{reason.code}"
    else t("dictionary.show.matched_name")
    end
  end

  def apolo_coded?(entity_type)
    Dictionary.model_for!(entity_type).include?(ApoloCoded)
  end

  # The entry's Apolo code from the mappings already loaded with it, so a list
  # of a hundred tests does not ask for each one separately.
  def apolo_code_of(entry)
    entry.external_mappings.find { |mapping| mapping.system == ExternalMapping::APOLO && !mapping.merged }
         &.external_code
  end
end
