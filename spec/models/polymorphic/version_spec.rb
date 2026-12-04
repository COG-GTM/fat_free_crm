# frozen_string_literal: true

# Copyright (c) 2008-2013 Michael Dvorkin and contributors.
#
# Fat Free CRM is freely distributable under the terms of MIT license.
# See MIT-LICENSE file or http://www.opensource.org/licenses/mit-license.php
#------------------------------------------------------------------------------
# == Schema Information
#
# Table name: versions
#
#  id           :integer         not null, primary key
#  user_id      :integer
#  item_id   :integer
#  item_type :string(255)
#  event       :string(32)      default("create")
#  info         :string(255)     default("")
#  private      :boolean         default(FALSE)
#  created_at   :datetime
#  updated_at   :datetime
#

require File.expand_path(File.dirname(__FILE__) + '/../../spec_helper')

describe Version, versioning: true do
  let(:current_user) { create(:user) }
  before { PaperTrail.request.whodunnit = current_user.id.to_s }

  it "should create a new instance given valid attributes" do
    create(:version, whodunnit: PaperTrail.request.whodunnit, item: create(:lead))
  end

  describe "with multiple version records" do
    before do
      @lead = create(:lead)

      %w[create destroy update view].each do |event|
        create(:version, event: event, item: @lead, whodunnit: PaperTrail.request.whodunnit)
        create(:version, event: event, item: @lead, whodunnit: "1")
      end
    end

    it "should not include view events" do
      @versions = Version.for(current_user).exclude_events(:view)
      expect(@versions.pluck(:event).sort).not_to include('view')
    end

    it "should exclude create, update and destroy events" do
      @versions = Version.for(current_user).exclude_events(:create, :update, :destroy)
      expect(@versions.pluck(:event)).not_to include('create')
      expect(@versions.pluck(:event)).not_to include('update')
      expect(@versions.pluck(:event)).not_to include('destroy')
    end

    it "should include only destroy events" do
      @versions = Version.for(current_user).include_events(:destroy)
      expect(@versions.pluck(:event).uniq).to eq(['destroy'])
    end

    it "should include create and update events" do
      @versions = Version.for(current_user).include_events(:create, :update)
      expect(@versions.pluck(:event).uniq.sort).to eq(%w[create update])
    end

    it "should select all versions for a given user" do
      @versions = Version.for(current_user)
      expect(@versions.map(&:whodunnit).uniq).to eq([current_user.id.to_s])
    end
  end

  %w[account campaign contact lead opportunity task].each do |item|
    describe "Create, update, and delete (#{item})" do
      before :each do
        @item = create(item.to_sym, user: current_user)
        @conditions = { item_id: @item.id, item_type: @item.class.name, whodunnit: PaperTrail.request.whodunnit }
      end

      it "should add a version when creating new #{item}" do
        @version = Version.where(@conditions.merge(event: 'create')).first
        expect(@version).not_to eq(nil)
      end

      it "should add a version when updating existing #{item}" do
        if @item.respond_to?(:full_name)
          @item.update(first_name: "Billy", last_name: "Bones")
        else
          @item.update(name: "Billy Bones")
        end
        @version = Version.where(@conditions.merge(event: 'update')).first

        expect(@version).not_to eq(nil)
      end

      it "should add a version when deleting #{item}" do
        @item.destroy
        @version = Version.where(@conditions.merge(event: 'destroy')).first

        expect(@version).not_to eq(nil)
      end

      it "should add a version when commenting on a #{item}" do
        @comment = create(:comment, commentable: @item, user: current_user)

        @version = Version.where(related_id: @item.id, related_type: @item.class.name, whodunnit: PaperTrail.request.whodunnit, event: 'create').first
        expect(@version).not_to eq(nil)
      end

      # NOTE: This to ensure that the yaml_column_permitted_classes config option in
      # application.rb is set correctly. If this test fails, then you need to add the
      # class to the list of permitted classes.
      it "should include version object changes when updating existing #{item}" do
        if @item.respond_to?(:full_name)
          previous_name_attributes = @item.attributes.slice('first_name', 'last_name')
          @item.update(first_name: "Billy", last_name: "Bones")
        else
          previous_name_attributes = @item.attributes.slice('name')
          @item.update(name: "Billy Bones")
        end
        @version = Version.where(@conditions.merge(event: 'update')).first

        expect(@version.object).to be_present
        expect(@version.reify.attributes).to include(previous_name_attributes)
      end
    end
  end

  describe "Recently viewed items (task)" do
    before do
      @task = create(:task)
      @conditions = { item_id: @task.id, item_type: @task.class.name }
    end

    it "creating a new task should not add it to recently viewed items list" do
      versions = Version.where(@conditions)
      expect(versions.pluck(:event)).to include('create') # but not view
    end

    it "updating a new task should not add it to recently viewed items list" do
      @task.update(name: 'New Name')

      versions = Version.where(@conditions)
      expect(versions.pluck(:event).sort).to eq(%w[create update]) # but not view
    end
  end

  describe "Action refinements for task updates" do
    before do
      @task = create(:task, user: current_user)
      @conditions = { item_id: @task.id, item_type: @task.class.name, whodunnit: PaperTrail.request.whodunnit }
    end

    it "should create 'completed' task event" do
      @task.update(completed_at: 1.second.ago)

      versions = Version.where(@conditions)
      expect(versions.pluck(:event)).to include('complete')
    end

    it "should create 'reassigned' task event" do
      @task.update(assigned_to: current_user.id + 1)

      versions = Version.where(@conditions)
      expect(versions.pluck(:event)).to include('reassign')
    end

    it "should create 'rescheduled' task event" do
      @task.update(bucket: "due_tomorrow") # FactoryBot creates :due_asap task

      versions = Version.where(@conditions)
      expect(versions.pluck(:event)).to include('reschedule')
    end
  end

  describe "Rejecting a lead" do
    before do
      @lead = create(:lead, user: current_user, status: "new")
      @conditions = { item_id: @lead.id, item_type: @lead.class.name, whodunnit: PaperTrail.request.whodunnit }
    end

    it "should create 'rejected' lead event" do
      @lead.update(status: "rejected")

      versions = Version.where(@conditions)
      expect(versions.pluck(:event)).to include('reject')
    end
  end

  describe "Permissions" do
    before do
      @user = create(:user)
      Version.delete_all
    end

    it "should not show the create/update versions if the item is private" do
      @item = create(:account, user: current_user, access: "Private")
      @item.update(name: 'New Name')

      versions = Version.where(item_id: @item.id, item_type: @item.class.name)
      expect(versions.pluck(:event).sort).to eq(%w[create update])

      visible_versions = Version.visible_to(@user)
      expect(visible_versions).to eq([])
    end

    it "should not show the destroy version if the item is private" do
      @item = create(:account, user: current_user, access: "Private")
      @item.destroy

      versions = Version.where(item_id: @item.id, item_type: @item.class.name)
      expect(versions.pluck(:event).sort).to eq(%w[create destroy])

      visible_versions = Version.visible_to(@user)
      expect(visible_versions).to eq([])
    end

    it "should not show create/update versions if the item was not shared with the user" do
      @item = create(:account,
                     user: current_user,
                     access: "Shared",
                     permissions: [build(:permission, user: current_user, asset: @item)])
      @item.update(name: 'New Name')

      versions = Version.where(item_id: @item.id, item_type: @item.class.name)
      expect(versions.pluck(:event).sort).to eq(%w[create update])

      visible_versions = Version.visible_to(@user)
      expect(visible_versions).to eq([])
    end

    it "should not show the destroy version if the item was not shared with the user" do
      @item = create(:account,
                     user: current_user,
                     access: "Shared",
                     permissions: [build(:permission, user: current_user, asset: @item)])
      @item.destroy

      versions = Version.where(item_id: @item.id, item_type: @item.class.name)
      expect(versions.pluck(:event).sort).to eq(%w[create destroy])

      visible_versions = Version.visible_to(@user)
      expect(visible_versions).to eq([])
    end

    it "should show create/update versions if the item was shared with the user" do
      @item = create(:account,
                     user: current_user,
                     access: "Shared",
                     permissions: [build(:permission, user: @user, asset: @item)])
      @item.update(name: 'New Name')

      versions = Version.where(item_id: @item.id, item_type: @item.class.name)
      expect(versions.pluck(:event).sort).to eq(%w[create update])

      visible_versions = Version.visible_to(@user)
      expect(visible_versions.map(&:event).sort).to eq(%w[create update])
    end
  end

  describe ".recent_for_user" do
    before { Version.delete_all }

    it "returns distinct entities ordered by most recent created_at and skips deleted items and non-entity types" do
      base_time = Time.zone.local(2026, 1, 1, 12, 0, 0)
      account = create(:account, user: current_user)
      contact = create(:contact, user: current_user)
      deleted_lead = create(:lead, user: current_user)
      task = create(:task, user: current_user)
      other_user = create(:user)
      other_account = create(:account, user: other_user)
      Version.delete_all

      create(:version, item: account, event: 'view', whodunnit: current_user.id.to_s, created_at: base_time + 1.minute)
      latest_contact = create(:version, item: contact, event: 'update', whodunnit: current_user.id.to_s, created_at: base_time + 2.minutes)
      latest_account = create(:version, item: account, event: 'view', whodunnit: current_user.id.to_s, created_at: base_time + 3.minutes)
      create(:version, item: deleted_lead, event: 'view', whodunnit: current_user.id.to_s, created_at: base_time + 4.minutes)
      create(:version, item: task, event: 'view', whodunnit: current_user.id.to_s, created_at: base_time + 5.minutes)
      create(:version, item: other_account, event: 'view', whodunnit: other_user.id.to_s, created_at: base_time + 6.minutes)
      deleted_lead.destroy

      result = Version.recent_for_user(current_user)
      expect(result.map(&:id)).to eq([latest_account.id, latest_contact.id])
    end

    it "uses a single pass even when a user has many repeated versions on a few entities" do
      base_time = Time.zone.local(2026, 1, 1, 12, 0, 0)
      accounts = Array.new(3) { create(:account, user: current_user) }
      Version.delete_all

      60.times do |i|
        create(:version, item: accounts[i % 3], event: 'view', whodunnit: current_user.id.to_s, created_at: base_time + i.seconds)
      end

      queries = []
      callback = lambda do |*, payload|
        next if payload[:name] == 'SCHEMA' || payload[:cached]

        queries << payload[:sql]
      end

      result = ActiveSupport::Notifications.subscribed(callback, 'sql.active_record') do
        Version.recent_for_user(current_user)
      end

      expect(result.map(&:item_id)).to eq([accounts[2].id, accounts[1].id, accounts[0].id])
      expect(queries.size).to be <= 3
    end

    it "fetches subsequent batches when deleted items occupy the first batch" do
      base_time = Time.zone.local(2026, 1, 1, 12, 0, 0)
      live_accounts = Array.new(3) { create(:account, user: current_user) }
      deleted_accounts = Array.new(4) { create(:account, user: current_user) }
      Version.delete_all

      live_accounts.each_with_index do |acc, i|
        create(:version, item: acc, event: 'view', whodunnit: current_user.id.to_s, created_at: base_time + i.minutes)
      end
      deleted_accounts.each_with_index do |acc, i|
        create(:version, item: acc, event: 'view', whodunnit: current_user.id.to_s, created_at: base_time + (10 + i).minutes)
        acc.destroy
      end

      result = Version.recent_for_user(current_user, 2)
      expect(result.map(&:item_id)).to eq([live_accounts[2].id, live_accounts[1].id])
    end

    it "returns an empty array when limit is zero or negative" do
      expect(Version.recent_for_user(current_user, 0)).to eq([])
      expect(Version.recent_for_user(current_user, -1)).to eq([])
    end

    it "keeps different entity types with the same id and breaks timestamp ties by version id" do
      account = create(:account, user: current_user)
      contact = create(:contact, id: account.id, user: current_user)
      Version.delete_all
      timestamp = Time.zone.local(2026, 1, 1, 12, 0, 0)
      create(:version, item: account, event: "view", whodunnit: current_user.id.to_s, created_at: timestamp)
      contact_version = create(:version, item: contact, event: "create", whodunnit: current_user.id.to_s, created_at: timestamp)
      account_version = create(:version, item: account, event: "update", whodunnit: current_user.id.to_s, created_at: timestamp)

      expect(Version.recent_for_user(current_user)).to eq([account_version, contact_version])
    end

    it "does not let another user's newer interaction displace this user's version of a public entity" do
      account = create(:account, user: current_user, access: "Public")
      other_user = create(:user)
      Version.delete_all
      timestamp = Time.zone.local(2026, 1, 1, 12, 0, 0)
      own_version = create(:version, item: account, event: "view", whodunnit: current_user.id.to_s, created_at: timestamp)
      other_version = create(:version, item: account, event: "view", whodunnit: other_user.id.to_s, created_at: timestamp + 1.minute)

      expect(Version.recent_for_user(current_user)).to eq([own_version])
      expect(Version.recent_for_user(other_user)).to eq([other_version])
    end

    it "returns the ten newest items by default and honors a larger explicit limit" do
      recent_accounts = create_list(:account, 10, user: current_user)
      older_accounts = create_list(:account, 2, user: current_user)
      Version.delete_all
      timestamp = Time.zone.local(2026, 1, 1, 12, 0, 0)
      versions = (older_accounts + recent_accounts).each_with_index.map do |account, index|
        create(:version, item: account, whodunnit: current_user.id.to_s, created_at: timestamp + index.minutes)
      end

      expect(Version.recent_for_user(current_user)).to eq(versions.reverse.first(10))
      expect(Version.recent_for_user(current_user, 11)).to eq(versions.reverse.first(11))
    end

    it "returns an empty array when the user has no versions" do
      expect(Version.recent_for_user(current_user)).to eq([])
    end
  end
end
