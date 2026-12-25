// The retired OracleFeederCap functions (abort stubs), feeder cap destruction, module init and oracle
// version migration.
//
// Abort tests: a test that expects an abort ends with the aborting call. test_scenario cannot
// continue after an abort, so "nothing changed" is shown by pinning the exact state right before
// the call; the transaction rollback does the rest.
#[test_only]
module oracle::feeder_cap_tests {
    use std::vector;
    use sui::clock::{Self, Clock};
    use sui::event;
    use sui::object::{Self, ID};
    use sui::sui::SUI;
    use sui::test_scenario::{Self, Scenario};

    use oracle::config::{Self, OracleConfig};
    use oracle::oracle::{Self, OracleAdminCap, OracleFeederCap, PriceOracle, PriceUpdated};
    use oracle::oracle_manage;
    use oracle::price_feed_test_helpers as helpers;

    const OWNER: address = @0xA;

    const ID_A: u8 = 0;
    const PRICE_A: u256 = 9_900_000;
    const DECIMAL_A: u8 = 6;
    const ID_B: u8 = 1;
    const PRICE_B: u256 = 2_500_000_000;
    const DECIMAL_B: u8 = 9;
    // Prices different from the stored ones, so a write would be visible.
    const NEW_PRICE_A: u256 = 10_000_000;
    const NEW_PRICE_B: u256 = 2_600_000_000;

    const REG_TIME: u64 = 1_000;
    const CALL_TIME: u64 = 6_000;

    // Feed parameters for the version_migrate fixture (any valid set).
    const MAX_TIMESTAMP_DIFF: u64 = 60_000;
    const THRESHOLD1: u64 = 100;
    const THRESHOLD2: u64 = 200;
    const MAX_DURATION: u64 = 10_000;
    const SPAN: u64 = 1_000;
    const MAX_PRICE: u256 = 2_000_000_000;
    const MIN_PRICE: u256 = 500_000_000;
    const HISTORY_TTL: u64 = 60_000;

    // init_for_testing (mints OracleAdminCap, one OracleFeederCap and the shared PriceOracle),
    // then registers ID_A and ID_B at REG_TIME through the admin path.
    fun setup_with_prices(): (Scenario, Clock) {
        let scenario = test_scenario::begin(OWNER);
        oracle::init_for_testing(test_scenario::ctx(&mut scenario));
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, REG_TIME);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let admin_cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            oracle::register_token_price(&admin_cap, &clock, &mut price_oracle, ID_A, PRICE_A, DECIMAL_A);
            oracle::register_token_price(&admin_cap, &clock, &mut price_oracle, ID_B, PRICE_B, DECIMAL_B);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, admin_cap);
        };
        test_scenario::next_tx(&mut scenario, OWNER);
        (scenario, clock)
    }

    // With a valid feeder cap, a registered feed and a different price the call aborts 0 in
    // oracle::oracle. Stored value, decimal and timestamp are pinned right before the call; no
    // PriceUpdated event exists in the transaction before the call.
    #[test]
    #[expected_failure(abort_code = 0, location = oracle::oracle)]
    fun test_update_token_price_aborts_with_valid_cap_and_registered_feed() {
        let (scenario, clock) = setup_with_prices();
        let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
        let feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(&scenario);
        helpers::assert_price_exact(&mut scenario, &price_oracle, ID_A, PRICE_A, DECIMAL_A, REG_TIME, 1);
        helpers::assert_no_event<PriceUpdated>(10);
        clock::set_for_testing(&mut clock, CALL_TIME);

        oracle::update_token_price(&feeder_cap, &clock, &mut price_oracle, ID_A, NEW_PRICE_A);

        test_scenario::return_to_sender(&scenario, feeder_cap);
        test_scenario::return_shared(price_oracle);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Two registered ids. Both complete Price tuples are pinned before the call; the stub aborts 0.
    #[test]
    #[expected_failure(abort_code = 0, location = oracle::oracle)]
    fun test_update_token_price_batch_aborts_with_two_registered_ids() {
        let (scenario, clock) = setup_with_prices();
        let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
        let feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(&scenario);
        helpers::assert_price_exact(&mut scenario, &price_oracle, ID_A, PRICE_A, DECIMAL_A, REG_TIME, 1);
        helpers::assert_price_exact(&mut scenario, &price_oracle, ID_B, PRICE_B, DECIMAL_B, REG_TIME, 11);
        helpers::assert_no_event<PriceUpdated>(20);
        clock::set_for_testing(&mut clock, CALL_TIME);

        oracle::update_token_price_batch(&feeder_cap, &clock, &mut price_oracle, vector[ID_A, ID_B], vector[NEW_PRICE_A, NEW_PRICE_B]);

        test_scenario::return_to_sender(&scenario, feeder_cap);
        test_scenario::return_shared(price_oracle);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Empty vectors.
    #[test]
    #[expected_failure(abort_code = 0, location = oracle::oracle)]
    fun test_update_token_price_batch_aborts_with_empty_vectors() {
        let (scenario, clock) = setup_with_prices();
        let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
        let feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(&scenario);
        helpers::assert_price_exact(&mut scenario, &price_oracle, ID_A, PRICE_A, DECIMAL_A, REG_TIME, 1);
        helpers::assert_price_exact(&mut scenario, &price_oracle, ID_B, PRICE_B, DECIMAL_B, REG_TIME, 11);
        clock::set_for_testing(&mut clock, CALL_TIME);

        oracle::update_token_price_batch(&feeder_cap, &clock, &mut price_oracle, vector<u8>[], vector<u256>[]);

        test_scenario::return_to_sender(&scenario, feeder_cap);
        test_scenario::return_shared(price_oracle);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Two ids and one price: the stub aborts 0, not price_length_not_match (6010).
    #[test]
    #[expected_failure(abort_code = 0, location = oracle::oracle)]
    fun test_update_token_price_batch_aborts_with_mismatched_lengths() {
        let (scenario, clock) = setup_with_prices();
        let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
        let feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(&scenario);
        helpers::assert_price_exact(&mut scenario, &price_oracle, ID_A, PRICE_A, DECIMAL_A, REG_TIME, 1);
        helpers::assert_price_exact(&mut scenario, &price_oracle, ID_B, PRICE_B, DECIMAL_B, REG_TIME, 11);
        clock::set_for_testing(&mut clock, CALL_TIME);

        oracle::update_token_price_batch(&feeder_cap, &clock, &mut price_oracle, vector[ID_A, ID_B], vector[NEW_PRICE_A]);

        test_scenario::return_to_sender(&scenario, feeder_cap);
        test_scenario::return_shared(price_oracle);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // The real module init (through oracle::init_production_for_testing; init_for_testing is a
    // different body that also mints a feeder cap): its transaction creates exactly two objects,
    // one OracleAdminCap transferred to the sender and one shared PriceOracle, emits no event and
    // mints no OracleFeederCap. The PriceOracle is at the current version, empty (registering
    // ID_A succeeds) and has update_interval 30000 (pinned by assert_price_exact).
    #[test]
    fun test_production_init_mints_admin_cap_and_price_oracle_but_no_feeder_cap() {
        let scenario = test_scenario::begin(OWNER);
        oracle::init_production_for_testing(test_scenario::ctx(&mut scenario));
        let effects = test_scenario::next_tx(&mut scenario, OWNER);

        let admin_caps = test_scenario::ids_for_sender<OracleAdminCap>(&scenario);
        assert!(vector::length(&admin_caps) == 1, 1);
        let admin_cap_id = *vector::borrow(&admin_caps, 0);
        assert!(vector::length(&test_scenario::ids_for_sender<OracleFeederCap>(&scenario)) == 0, 2);
        assert!(test_scenario::has_most_recent_for_sender<OracleFeederCap>(&scenario) == false, 3);
        assert!(test_scenario::has_most_recent_shared<OracleFeederCap>() == false, 4);
        assert!(test_scenario::has_most_recent_immutable<OracleFeederCap>() == false, 5);

        let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
        let price_oracle_id = object::id(&price_oracle);
        let created = test_scenario::created(&effects);
        assert!(vector::length(&created) == 2, 6);
        assert!(vector::contains(&created, &admin_cap_id) == true, 7);
        assert!(vector::contains(&created, &price_oracle_id) == true, 8);
        assert!(test_scenario::shared(&effects) == vector[price_oracle_id], 9);
        let transferred = test_scenario::transferred_to_account(&effects);
        assert!(sui::vec_map::length(&transferred) == 1, 10);
        assert!(*sui::vec_map::get(&transferred, &admin_cap_id) == OWNER, 11);
        assert!(test_scenario::num_user_events(&effects) == 0, 12);
        oracle::version_verification_for_testing(&price_oracle);

        let admin_cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, REG_TIME);
        oracle::register_token_price(&admin_cap, &clock, &mut price_oracle, ID_A, PRICE_A, DECIMAL_A);
        helpers::assert_price_exact(&mut scenario, &price_oracle, ID_A, PRICE_A, DECIMAL_A, REG_TIME, 20);

        test_scenario::return_to_sender(&scenario, admin_cap);
        test_scenario::return_shared(price_oracle);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // With a valid OracleAdminCap, create_feeder aborts 0 in oracle::oracle. The sender owns exactly the
    // one feeder cap init_for_testing minted.
    #[test]
    #[expected_failure(abort_code = 0, location = oracle::oracle)]
    fun test_create_feeder_aborts_with_valid_admin_cap() {
        let (scenario, clock) = setup_with_prices();
        let admin_cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
        assert!(vector::length(&test_scenario::ids_for_sender<OracleFeederCap>(&scenario)) == 1, 1);

        oracle::create_feeder(&admin_cap, test_scenario::ctx(&mut scenario));

        test_scenario::return_to_sender(&scenario, admin_cap);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Two distinct feeder caps owned by OWNER: init_for_testing mints one per run, so it runs twice
    // (each run also mints an admin cap and shares a PriceOracle). ID_A is registered at REG_TIME in
    // the second PriceOracle.
    // Returns (scenario, clock, cap_a, cap_b, price_oracle_id), positioned at a new transaction.
    fun setup_two_feeder_caps(): (Scenario, Clock, ID, ID, ID) {
        let scenario = test_scenario::begin(OWNER);
        oracle::init_for_testing(test_scenario::ctx(&mut scenario));
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, REG_TIME);
        test_scenario::next_tx(&mut scenario, OWNER);
        let cap_a = option_id(test_scenario::most_recent_id_for_sender<OracleFeederCap>(&scenario));
        oracle::init_for_testing(test_scenario::ctx(&mut scenario));
        test_scenario::next_tx(&mut scenario, OWNER);
        let cap_b = option_id(test_scenario::most_recent_id_for_sender<OracleFeederCap>(&scenario));
        let price_oracle_id;
        {
            let admin_cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            price_oracle_id = object::id(&price_oracle);
            oracle::register_token_price(&admin_cap, &clock, &mut price_oracle, ID_A, PRICE_A, DECIMAL_A);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, admin_cap);
        };
        test_scenario::next_tx(&mut scenario, OWNER);
        (scenario, clock, cap_a, cap_b, price_oracle_id)
    }

    fun option_id(id: std::option::Option<ID>): ID {
        std::option::destroy_some(id)
    }

    // Destroys `target` (no PriceOracle is passed) and checks that exactly that object was
    // deleted, that `other` is the only feeder cap left, and that the registered price tuple is
    // unchanged. Uses assert codes code .. code + 8.
    fun destroy_and_check(scenario: &mut Scenario, target: ID, other: ID, price_oracle_id: ID, code: u64) {
        let cap = test_scenario::take_from_sender_by_id<OracleFeederCap>(scenario, target);
        oracle::destroy_feeder_cap(cap);
        let effects = test_scenario::next_tx(scenario, OWNER);
        assert!(test_scenario::deleted(&effects) == vector[target], code);
        assert!(test_scenario::ids_for_sender<OracleFeederCap>(scenario) == vector[other], code + 1);
        assert!(test_scenario::num_user_events(&effects) == 0, code + 2);
        let price_oracle = test_scenario::take_shared_by_id<PriceOracle>(scenario, price_oracle_id);
        helpers::assert_price_exact(scenario, &price_oracle, ID_A, PRICE_A, DECIMAL_A, REG_TIME, code + 3);
        test_scenario::return_shared(price_oracle);
    }

    // Destroying A deletes exactly A; B stays and is still usable: it can be taken and destroyed
    // in a later transaction, which deletes exactly B. The price tuple never changes.
    #[test]
    fun test_destroy_first_feeder_cap_leaves_second_usable() {
        let (scenario, clock, cap_a, cap_b, price_oracle_id) = setup_two_feeder_caps();
        let owned = test_scenario::ids_for_sender<OracleFeederCap>(&scenario);
        assert!(vector::length(&owned) == 2, 1);
        assert!(vector::contains(&owned, &cap_a) == true, 2);
        assert!(vector::contains(&owned, &cap_b) == true, 3);
        assert!(cap_a != cap_b, 4);

        destroy_and_check(&mut scenario, cap_a, cap_b, price_oracle_id, 10);
        test_scenario::next_tx(&mut scenario, OWNER);

        let cap = test_scenario::take_from_sender_by_id<OracleFeederCap>(&scenario, cap_b);
        oracle::destroy_feeder_cap(cap);
        let effects = test_scenario::next_tx(&mut scenario, OWNER);
        assert!(test_scenario::deleted(&effects) == vector[cap_b], 30);
        assert!(vector::length(&test_scenario::ids_for_sender<OracleFeederCap>(&scenario)) == 0, 31);

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Destroying B deletes exactly B and leaves A.
    #[test]
    fun test_destroy_second_feeder_cap_leaves_first() {
        let (scenario, clock, cap_a, cap_b, price_oracle_id) = setup_two_feeder_caps();
        assert!(vector::length(&test_scenario::ids_for_sender<OracleFeederCap>(&scenario)) == 2, 1);

        destroy_and_check(&mut scenario, cap_b, cap_a, price_oracle_id, 10);

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // After A is destroyed, presenting A again fails object lookup. In test_scenario this is
    // EObjectNotFound (4) in sui::test_scenario; on chain the transaction is rejected at input
    // object validation before any Move code runs.
    // destroy_and_check also takes a cap by id; with the same fixture it passes in
    // test_destroy_first_feeder_cap_leaves_second_usable, so the only lookup that can abort with 4
    // here is the final one.
    #[test]
    #[expected_failure(abort_code = 4, location = sui::test_scenario)]
    fun test_reusing_destroyed_feeder_cap_fails_lookup() {
        let (scenario, clock, cap_a, cap_b, price_oracle_id) = setup_two_feeder_caps();
        destroy_and_check(&mut scenario, cap_a, cap_b, price_oracle_id, 1);

        let cap = test_scenario::take_from_sender_by_id<OracleFeederCap>(&scenario, cap_a);

        oracle::destroy_feeder_cap(cap);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // oracle::version_migrate is an abort-0 stub; the PriceOracle passes the version check right
    // before the call (its version equals constants::version()).
    #[test]
    #[expected_failure(abort_code = 0, location = oracle::oracle)]
    fun test_retired_oracle_version_migrate_entry_aborts() {
        let (scenario, clock) = setup_with_prices();
        let admin_cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
        let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
        oracle::version_verification_for_testing(&price_oracle);
        helpers::assert_price_exact(&mut scenario, &price_oracle, ID_A, PRICE_A, DECIMAL_A, REG_TIME, 1);

        oracle::version_migrate(&admin_cap, &mut price_oracle);

        test_scenario::return_shared(price_oracle);
        test_scenario::return_to_sender(&scenario, admin_cap);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // oracle_manage::version_migrate on objects already at the current version, called twice in
    // one transaction: both objects still pass their exact-version checks
    // (pre_check_version asserts version == constants::version()), the transaction emits no
    // event, and the feed and both price tuples are exactly as before.
    #[test]
    fun test_manage_version_migrate_same_version_is_noop() {
        let (scenario, clock) = setup_with_prices();
        let feed_id;
        {
            let admin_cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            oracle_manage::create_config(&admin_cap, test_scenario::ctx(&mut scenario));
            test_scenario::return_to_sender(&scenario, admin_cap);
        };
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let admin_cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            oracle_manage::create_price_feed<SUI>(
                &admin_cap, &mut cfg, ID_A, MAX_TIMESTAMP_DIFF, THRESHOLD1, THRESHOLD2, MAX_DURATION,
                SPAN, MAX_PRICE, MIN_PRICE, HISTORY_TTL, test_scenario::ctx(&mut scenario)
            );
            feed_id = *vector::borrow(&config::get_vec_feeds(&cfg), 0);
            test_scenario::return_shared(cfg);
            test_scenario::return_to_sender(&scenario, admin_cap);
        };
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let admin_cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);

            oracle_manage::version_migrate(&admin_cap, &mut cfg, &mut price_oracle);
            oracle_manage::version_migrate(&admin_cap, &mut cfg, &mut price_oracle);

            config::version_verification(&cfg);
            oracle::version_verification_for_testing(&price_oracle);
            assert!(event::num_events() == 0, 1);
            assert!(config::get_vec_feeds(&cfg) == vector[feed_id], 2);
            assert!(config::is_paused(&cfg) == false, 3);
            assert!(config::get_oracle_id(&cfg, feed_id) == ID_A, 4);
            assert!(config::get_max_timestamp_diff(&cfg, feed_id) == MAX_TIMESTAMP_DIFF, 5);
            assert!(config::get_price_diff_threshold1(&cfg, feed_id) == THRESHOLD1, 6);
            assert!(config::get_price_diff_threshold2(&cfg, feed_id) == THRESHOLD2, 7);
            assert!(config::get_max_duration_within_thresholds(&cfg, feed_id) == MAX_DURATION, 8);
            assert!(config::get_maximum_allowed_span_percentage(&cfg, feed_id) == SPAN, 9);
            assert!(config::get_maximum_effective_price(&cfg, feed_id) == MAX_PRICE, 10);
            assert!(config::get_minimum_effective_price(&cfg, feed_id) == MIN_PRICE, 11);
            assert!(config::get_diff_threshold2_timer(&cfg, feed_id) == 0, 12);
            helpers::assert_price_exact(&mut scenario, &price_oracle, ID_A, PRICE_A, DECIMAL_A, REG_TIME, 20);
            helpers::assert_price_exact(&mut scenario, &price_oracle, ID_B, PRICE_B, DECIMAL_B, REG_TIME, 30);

            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(cfg);
            test_scenario::return_to_sender(&scenario, admin_cap);
        };
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }
}
