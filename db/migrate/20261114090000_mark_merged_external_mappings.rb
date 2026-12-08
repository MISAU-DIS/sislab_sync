# frozen_string_literal: true

# A client system's code that no longer has an entry of its own.
#
# The national catalogue keeps each measurement once. Where a laboratory system
# held the same measurement under several codes, one of them names the entry and
# the others are `merged` into it: they still translate, so a result filed under
# the old code finds its national entry, but they are not what the entry was
# created from and the catalogue importer must not take them for its identity.
#
# The dictionary feed carries these codes inside each entry. Entries published
# before it did have to move once, or a node that is already caught up would
# never learn the codes of what it holds.
class MarkMergedExternalMappings < ActiveRecord::Migration[8.1]
  def up
    add_column :external_mappings, :merged, :boolean, null: false, default: false

    republish_mapped_entries if SislabSync.national?
  end

  def down
    remove_column :external_mappings, :merged
  end

  private

  def republish_mapped_entries
    ExternalMapping.reset_column_information

    Dictionary.models.each do |model|
      model.published.where(uuid: ExternalMapping.published.select(:entity_uuid)).find_each(&:touch_revision!)
    end
  end
end
