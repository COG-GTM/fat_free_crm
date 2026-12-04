# frozen_string_literal: true

# Copyright (c) 2008-2013 Michael Dvorkin and contributors.
#
# Fat Free CRM is freely distributable under the terms of MIT license.
# See MIT-LICENSE file or http://www.opensource.org/licenses/mit-license.php
#------------------------------------------------------------------------------
require 'spec_helper'

describe "shared/_recently" do
  before { login }

  it "renders a message when the user has no recent items" do
    render partial: "shared/recently"
    expect(rendered).to have_text(I18n.t(:recent_items))
    expect(rendered).to have_text(I18n.t(:no_recent_items))
  end

  it "renders each recently touched entity once, newest first, marking the last entry" do
    base_time = Time.zone.local(2026, 1, 1, 12, 0, 0)
    alpha = create(:account, name: "Alpha Inc", user: current_user)
    bravo = create(:contact, first_name: "Bravo", last_name: "Person", user: current_user)
    Version.delete_all
    whodunnit = current_user.id.to_s
    create(:version, item: alpha, event: 'view', whodunnit: whodunnit, created_at: base_time + 1.minute)
    create(:version, item: bravo, event: 'view', whodunnit: whodunnit, created_at: base_time + 2.minutes)
    create(:version, item: alpha, event: 'view', whodunnit: whodunnit, created_at: base_time + 3.minutes)

    render partial: "shared/recently"

    links = Nokogiri::HTML(rendered).css("#recently li dt a").map(&:text)
    expect(links).to eq(["Alpha Inc", "Bravo Person"])
    rows = Nokogiri::HTML(rendered).css("#recently li")
    expect(rows.map { |row| row["class"].to_s.split.include?("last") }).to eq([false, true])
    expect(rows.last.text).to include("Bravo Person")
  end
end
