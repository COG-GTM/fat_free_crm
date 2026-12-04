# frozen_string_literal: true

# Copyright (c) 2008-2013 Michael Dvorkin and contributors.
#
# Fat Free CRM is freely distributable under the terms of MIT license.
# See MIT-LICENSE file or http://www.opensource.org/licenses/mit-license.php
#------------------------------------------------------------------------------
require 'features/acceptance_helper'

feature 'Recent Items', '
  In order to get back to what I was working on
  As a user
  I want the sidebar to list each entity I recently viewed once, newest first
' do
  before(:each) do
    do_login_if_not_already(first_name: 'Bill', last_name: 'Murray')
  end

  scenario 'lists repeatedly viewed entities once in most-recent-first order' do
    with_versioning do
      alpha = create(:account, name: 'Alpha Account', user: @user)
      bravo = create(:account, name: 'Bravo Account', user: @user)
      charlie = create(:contact, first_name: 'Charlie', last_name: 'Contact', user: @user)
      Version.delete_all

      Timecop.freeze(Time.zone.local(2026, 1, 1, 12, 0, 0)) { visit account_path(alpha) }
      Timecop.freeze(Time.zone.local(2026, 1, 1, 12, 1, 0)) { visit account_path(bravo) }
      Timecop.freeze(Time.zone.local(2026, 1, 1, 12, 2, 0)) { visit contact_path(charlie) }
      Timecop.freeze(Time.zone.local(2026, 1, 1, 12, 3, 0)) { visit account_path(alpha) }

      visit accounts_page
      within('#recently') do
        expect(page.all('dt a').map(&:text)).to eq(['Alpha Account', 'Charlie Contact', 'Bravo Account'])
      end
    end
  end

  scenario 'omits entities that were deleted and entities viewed only by another user' do
    with_versioning do
      kept = create(:account, name: 'Kept Account', user: @user)
      doomed = create(:account, name: 'Doomed Account', user: @user)
      someone_else = create(:user)
      theirs = create(:account, name: 'Their Account', user: someone_else, access: 'Public')
      Version.delete_all

      visit account_path(kept)
      visit account_path(doomed)
      create(:version, item: theirs, event: 'view', whodunnit: someone_else.id.to_s)
      doomed.destroy

      visit accounts_page
      within('#recently') do
        expect(page.all('dt a').map(&:text)).to eq(['Kept Account'])
      end
    end
  end
end
