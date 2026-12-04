# frozen_string_literal: true

# Copyright (c) 2008-2013 Michael Dvorkin and contributors.
#
# Fat Free CRM is freely distributable under the terms of MIT license.
# See MIT-LICENSE file or http://www.opensource.org/licenses/mit-license.php
#------------------------------------------------------------------------------
require File.expand_path(File.dirname(__FILE__) + '/../../spec_helper')

describe Version, ".recent_for_user", :versioning do
  let(:current_user) { create(:user) }
  let(:other_user) { create(:user) }
  let(:base_time) { Time.zone.local(2026, 1, 1, 12, 0, 0) }

  before { PaperTrail.request.whodunnit = current_user.id.to_s }

  def view_version(item, at:, user: current_user, event: 'view')
    create(:version, item: item, event: event, whodunnit: user.id.to_s, created_at: at)
  end

  # Verbatim port of the pre-PR #126 Ruby implementation, used as the parity oracle.
  def legacy_recent_for_user(user, limit = 10)
    versions = []
    offset = 0
    while versions.size < limit
      query = Version.includes(:item)
                     .where(whodunnit: user.id.to_s)
                     .where(item_type: ENTITIES)
                     .limit(limit * 2)
                     .offset(offset)
                     .default_order
      break if query.empty?

      versions += query.select { |v| v.item.present? }
      versions.uniq! { |v| [v.item_id, v.item_type] }
      offset += limit * 2
    end
    versions[0...10]
  end

  describe "parity with the legacy Ruby deduplication" do
    it "returns the same versions as the legacy implementation on a mixed, noisy history" do
      entities = { account: 3, contact: 3, lead: 3, campaign: 2, opportunity: 2 }.flat_map do |factory, count|
        Array.new(count) { create(factory, user: current_user) }
      end
      tasks = Array.new(2) { create(:task, user: current_user) }
      Version.delete_all

      rng = Random.new(126)
      # Shuffled timestamps so created_at order differs from insertion (id) order.
      minute_offsets = (0...150).to_a.shuffle(random: rng)
      150.times do |i|
        at = base_time + minute_offsets[i].minutes
        case i % 7
        when 0 then view_version(tasks.sample(random: rng), at: at)
        when 1 then view_version(entities.sample(random: rng), at: at, user: other_user)
        else view_version(entities.sample(random: rng), at: at, event: %w[view update create].sample(random: rng))
        end
      end
      entities.last(3).each(&:destroy)

      expected = legacy_recent_for_user(current_user).map(&:id)
      expect(expected).not_to be_empty
      expect(expected).not_to eq(expected.sort.reverse)
      expect(Version.recent_for_user(current_user).map(&:id)).to eq(expected)
    end

    it "matches the legacy implementation when deleted entities push results past several batches" do
      live = Array.new(4) { create(:account, user: current_user) }
      deleted = Array.new(25) { create(:contact, user: current_user) }
      Version.delete_all

      live.each_with_index { |acc, i| 3.times { |j| view_version(acc, at: base_time + i.hours + j.minutes) } }
      deleted.each_with_index { |c, i| view_version(c, at: base_time + 1.day + i.minutes) }
      deleted.each(&:destroy)

      expected = legacy_recent_for_user(current_user).map(&:id)
      expect(expected.size).to eq(4)
      expect(Version.recent_for_user(current_user).map(&:id)).to eq(expected)
    end
  end

  describe "deduplication semantics" do
    it "does not collapse different entity types that share the same item_id" do
      account = create(:account, id: 90_126, user: current_user)
      contact = create(:contact, id: 90_126, user: current_user)
      Version.delete_all

      account_version = view_version(account, at: base_time + 1.minute)
      contact_version = view_version(contact, at: base_time + 2.minutes)

      expect(Version.recent_for_user(current_user).map(&:id)).to eq([contact_version.id, account_version.id])
    end

    it "ranks each entity by the current user's latest version, ignoring other users' later activity" do
      first = create(:account, user: current_user)
      second = create(:account, user: current_user)
      Version.delete_all

      own_first = view_version(first, at: base_time + 1.minute)
      own_second = view_version(second, at: base_time + 2.minutes)
      view_version(first, at: base_time + 3.minutes, user: other_user)

      expect(Version.recent_for_user(current_user).map(&:id)).to eq([own_second.id, own_first.id])
      expect(Version.recent_for_user(other_user).map(&:item_id)).to eq([first.id])
    end

    it "returns the most recent version of an entity regardless of event type" do
      account = create(:account, user: current_user)
      Version.delete_all

      view_version(account, at: base_time + 1.minute)
      latest = view_version(account, at: base_time + 2.minutes, event: 'update')

      expect(Version.recent_for_user(current_user).map(&:id)).to eq([latest.id])
    end

    it "breaks created_at ties deterministically by descending id" do
      first = create(:account, user: current_user)
      second = create(:account, user: current_user)
      Version.delete_all

      older_same_entity = view_version(first, at: base_time)
      newer_same_entity = view_version(first, at: base_time)
      other_entity = view_version(second, at: base_time)

      result = Version.recent_for_user(current_user).map(&:id)
      expect(result).to eq([other_entity.id, newer_same_entity.id])
      expect(result).not_to include(older_same_entity.id)
    end

    it "never returns a version for an entity type outside ENTITIES" do
      task = create(:task, user: current_user)
      Version.delete_all
      view_version(task, at: base_time)

      expect(Version.recent_for_user(current_user)).to eq([])
    end
  end

  describe "limit handling and termination" do
    it "returns an empty array for a user with no versions" do
      expect(Version.recent_for_user(other_user)).to eq([])
    end

    it "returns every distinct entity when there are fewer than the limit" do
      accounts = Array.new(3) { create(:account, user: current_user) }
      Version.delete_all
      accounts.each_with_index { |acc, i| view_version(acc, at: base_time + i.minutes) }

      expect(Version.recent_for_user(current_user).map(&:item_id)).to eq(accounts.reverse.map(&:id))
    end

    it "honours limits above 10 (the legacy code always truncated to 10)" do
      accounts = Array.new(12) { create(:account, user: current_user) }
      Version.delete_all
      accounts.each_with_index { |acc, i| view_version(acc, at: base_time + i.minutes) }

      expect(Version.recent_for_user(current_user, 12).map(&:item_id)).to eq(accounts.reverse.map(&:id))
      expect(Version.recent_for_user(current_user).size).to eq(10)
    end

    it "coerces string and nil limits with to_i" do
      accounts = Array.new(4) { create(:account, user: current_user) }
      Version.delete_all
      accounts.each_with_index { |acc, i| view_version(acc, at: base_time + i.minutes) }

      expect(Version.recent_for_user(current_user, "3").size).to eq(3)
      expect(Version.recent_for_user(current_user, nil)).to eq([])
    end

    it "returns live entities without duplicates when deleted entities span several batches" do
      live = Array.new(3) { create(:account, user: current_user) }
      deleted = Array.new(5) { create(:account, user: current_user) }
      Version.delete_all

      live.each_with_index do |acc, i|
        view_version(acc, at: base_time + i.minutes)
        view_version(acc, at: base_time + (i + 3).minutes)
      end
      deleted.each_with_index { |acc, i| view_version(acc, at: base_time + (10 + i).minutes) }
      deleted.each(&:destroy)

      result = Version.recent_for_user(current_user, 2)
      expect(result.map(&:item_id)).to eq([live[2].id, live[1].id])
    end

    it "ignores destroy-event versions whose item no longer exists" do
      kept = create(:account, user: current_user)
      removed = create(:account, user: current_user)
      Version.delete_all
      view_version(kept, at: base_time)
      removed.destroy

      expect(Version.where(item_type: 'Account', item_id: removed.id, event: 'destroy')).to exist
      expect(Version.recent_for_user(current_user).map(&:item_id)).to eq([kept.id])
    end
  end

  it "instantiates only the deduplicated versions, not every matching history row" do
    accounts = Array.new(3) { create(:account, user: current_user) }
    Version.delete_all
    60.times { |i| view_version(accounts[i % 3], at: base_time + i.seconds) }

    instantiated = 0
    callback = lambda do |*, payload|
      instantiated += payload[:record_count] if payload[:class_name] == 'Version'
    end
    result = ActiveSupport::Notifications.subscribed(callback, 'instantiation.active_record') do
      Version.recent_for_user(current_user)
    end

    expect(result.size).to eq(3)
    expect(instantiated).to eq(3)
  end

  it "grows the batch size when deleted entities keep the result short" do
    live = create(:account, user: current_user)
    deleted = Array.new(25) { create(:account, user: current_user) }
    Version.delete_all
    view_version(live, at: base_time)
    deleted.each_with_index { |acc, i| view_version(acc, at: base_time + (i + 1).minutes) }
    deleted.each(&:destroy)

    versions_queries = 0
    callback = lambda do |*, payload|
      next if payload[:name] == 'SCHEMA' || payload[:cached]

      versions_queries += 1 if payload[:sql].match?(/\bversions\b/i)
    end
    result = ActiveSupport::Notifications.subscribed(callback, 'sql.active_record') do
      Version.recent_for_user(current_user, 2)
    end

    expect(result.map(&:item_id)).to eq([live.id])
    # batch sizes 2, 4, 8, 16 cover the 26 ranked rows: one ranking query plus one load per batch.
    # Fixed batches of 2 would need 14 batches (28 queries).
    expect(versions_queries).to be_between(1, 8)
  end

  it "skips an entity already returned when new activity shifts it into the next batch" do
    live = Array.new(3) { create(:account, user: current_user) }
    deleted = create(:account, user: current_user)
    newcomer = create(:account, user: current_user)
    Version.delete_all
    live.each_with_index { |acc, i| view_version(acc, at: base_time - i.minutes) }
    view_version(deleted, at: base_time + 1.minute)
    deleted.destroy

    # After the first batch returns live[0], it is viewed again and a newer entity pushes
    # that new version into the second batch, so it arrives with a different version id.
    ranking_calls = 0
    allow(Version.connection).to receive(:select_values).and_wrap_original do |original, *args|
      ids = original.call(*args)
      ranking_calls += 1
      if ranking_calls == 1
        view_version(live[0], at: base_time + 1.hour)
        view_version(newcomer, at: base_time + 2.hours)
      end
      ids
    end

    result = Version.recent_for_user(current_user, 2)
    expect(ranking_calls).to be >= 2
    expect(result.map(&:item_id)).to eq([live[0].id, live[1].id])
  end

  it "returns Version records with their items eager loaded" do
    accounts = Array.new(3) { create(:account, user: current_user) }
    Version.delete_all
    accounts.each_with_index { |acc, i| view_version(acc, at: base_time + i.minutes) }

    account_queries = 0
    callback = lambda do |*, payload|
      next if payload[:name] == 'SCHEMA' || payload[:cached]

      account_queries += 1 if payload[:sql].match?(/\bFROM\s+"?accounts"?/i)
    end
    result = ActiveSupport::Notifications.subscribed(callback, 'sql.active_record') do
      Version.recent_for_user(current_user).each(&:item)
    end

    expect(result).to all(be_a(Version))
    expect(result.map(&:item)).to match_array(accounts)
    # One preload query for the single batch; lazy loading would run one per version.
    expect(account_queries).to eq(1)
  end
end
