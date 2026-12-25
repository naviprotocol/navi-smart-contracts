// Version gates on the oracle objects: the composite admin functions on an
// old PriceOracle, the dual-object migration through oracle_manage::version_migrate (contents kept,
// replay rules, newer objects), the read and update routes before and after it, and lazy
// initialisation of the composite tables on a migrated PriceOracle.
//
// Older and newer objects are simulated with the test-only `set_version_for_testing` setters on
// PriceOracle and OracleConfig. oracle_constants::version() is 5 (asserted below), so 4 is an older
// object and 6 a newer one.
#[test_only]
module oracle::oracle_object_version_tests {
    use std::bcs;
    use std::vector;
    use sui::clock::{Self, Clock};
    use sui::test_scenario::{Self, Scenario};

    use oracle::oracle::{Self, OracleAdminCap, OracleFeederCap, PriceOracle};
    use oracle::config::{Self, OracleConfig};
    use oracle::oracle_manage;
    use oracle::oracle_pro;
    use oracle::oracle_version;
    use oracle::oracle_provider::{pyth_provider, supra_provider, test_provider};
    use oracle::oracle_global;

    const OWNER: address = @0xA;

    const CURRENT: u64 = 5;   // oracle_constants::version() on this build
    const OLD: u64 = 4;
    const NEWER: u64 = 6;

    const DAY: u64 = 86_400_000;

    // oracle_global::init_protocol: feed 0 (ORACLE_SUI_TEST, decimal 6, registered at 1.000000).
    // Two extra plain prices are registered for the composite cases: an LST id below 200 and a ratio
    // id in the reserved range.
    const LST_ID: u8 = 5;
    const RATIO_ID: u8 = 200;
    const LST_PRICE: u256 = 2_000000000;       // 2.0, decimal 9
    const RATIO_PRICE: u256 = 1_068000000;     // 1.068, decimal 9
    // own x ratio / 10^ratio_decimal = 2_000000000 * 1_068000000 / 1e9 (inline exact)
    const LST_COMPOSITE_PRICE: u256 = 2_136000000;

    fun begin(): (Scenario, Clock) {
        let scenario = test_scenario::begin(OWNER);
        oracle_global::init_protocol(&mut scenario);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            oracle::register_token_price(&cap, &clock, &mut price_oracle, LST_ID, LST_PRICE, 9);
            oracle::register_token_price(&cap, &clock, &mut price_oracle, RATIO_ID, RATIO_PRICE, 9);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, cap);
        };
        (scenario, clock)
    }

    fun finish(scenario: Scenario, clock: Clock) {
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    fun set_versions(scenario: &mut Scenario, config_version: u64, oracle_version: u64) {
        test_scenario::next_tx(scenario, OWNER);
        let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
        let oracle_config = test_scenario::take_shared<OracleConfig>(scenario);
        config::set_version_for_testing(&mut oracle_config, config_version);
        oracle::set_version_for_testing(&mut price_oracle, oracle_version);
        test_scenario::return_shared(price_oracle);
        test_scenario::return_shared(oracle_config);
    }

    fun migrate(scenario: &mut Scenario) {
        test_scenario::next_tx(scenario, OWNER);
        let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
        let oracle_config = test_scenario::take_shared<OracleConfig>(scenario);
        let cap = test_scenario::take_from_sender<OracleAdminCap>(scenario);
        oracle_manage::version_migrate(&cap, &mut oracle_config, &mut price_oracle);
        test_scenario::return_shared(price_oracle);
        test_scenario::return_shared(oracle_config);
        test_scenario::return_to_sender(scenario, cap);
    }

    fun set_composite(scenario: &mut Scenario) {
        test_scenario::next_tx(scenario, OWNER);
        let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
        let cap = test_scenario::take_from_sender<OracleAdminCap>(scenario);
        oracle::set_composite(&cap, &mut price_oracle, LST_ID, RATIO_ID, test_scenario::ctx(scenario));
        test_scenario::return_shared(price_oracle);
        test_scenario::return_to_sender(scenario, cap);
    }

    fun assert_both_current(scenario: &mut Scenario) {
        test_scenario::next_tx(scenario, OWNER);
        let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
        let oracle_config = test_scenario::take_shared<OracleConfig>(scenario);
        config::version_verification(&oracle_config);               // aborts unless version == 5
        oracle::version_verification_for_testing(&price_oracle);    // aborts unless version == 5
        test_scenario::return_shared(price_oracle);
        test_scenario::return_shared(oracle_config);
    }

    // BCS of everything the migration must not touch: the config's pause flag and feed list, the feed
    // row with its three provider configs, and the three Price rows.
    fun contents(scenario: &mut Scenario): vector<u8> {
        test_scenario::next_tx(scenario, OWNER);
        let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
        let oracle_config = test_scenario::take_shared<OracleConfig>(scenario);
        let feeds = config::get_vec_feeds(&oracle_config);
        let feed_id = *vector::borrow(&feeds, 0);
        let b = bcs::to_bytes(&config::is_paused(&oracle_config));
        vector::append(&mut b, bcs::to_bytes(&feeds));
        vector::append(&mut b, bcs::to_bytes(config::get_price_feed(&oracle_config, feed_id)));
        vector::append(&mut b, bcs::to_bytes(config::get_oracle_provider_config(&oracle_config, feed_id, pyth_provider())));
        vector::append(&mut b, bcs::to_bytes(config::get_oracle_provider_config(&oracle_config, feed_id, supra_provider())));
        vector::append(&mut b, bcs::to_bytes(config::get_oracle_provider_config(&oracle_config, feed_id, test_provider())));
        vector::append(&mut b, bcs::to_bytes(oracle::price_object(&price_oracle, 0)));
        vector::append(&mut b, bcs::to_bytes(oracle::price_object(&price_oracle, LST_ID)));
        vector::append(&mut b, bcs::to_bytes(oracle::price_object(&price_oracle, RATIO_ID)));
        test_scenario::return_shared(price_oracle);
        test_scenario::return_shared(oracle_config);
        b
    }

    // Feed 0 through the two-source pipeline with both sources at `price` and fresh.
    fun pipeline_update(scenario: &mut Scenario, clock: &Clock, price: u256) {
        test_scenario::next_tx(scenario, OWNER);
        let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
        let oracle_config = test_scenario::take_shared<OracleConfig>(scenario);
        let feed_id = *vector::borrow(&config::get_vec_feeds(&oracle_config), 0);
        let now = clock::timestamp_ms(clock);
        oracle_pro::update_single_price_for_testing(clock, &mut oracle_config, &mut price_oracle, price, now, price, now, feed_id);
        test_scenario::return_shared(price_oracle);
        test_scenario::return_shared(oracle_config);
    }

    fun read_price(scenario: &mut Scenario, clock: &Clock, id: u8): (bool, u256, u8) {
        test_scenario::next_tx(scenario, OWNER);
        let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
        let (valid, price, decimal) = oracle::get_token_price(clock, &price_oracle, id);
        test_scenario::return_shared(price_oracle);
        (valid, price, decimal)
    }

    // The oracle version constant, so 4 / 6 above are the versions just before and just after it.
    #[test]
    public fun test_oracle_version_constants() {
        assert!(oracle_version::this_version() == CURRENT, 0);
        assert!(oracle_version::next_version() == NEWER, 1);
    }

    // ------------------------------------------------------------------ composite admin on an old PriceOracle

    #[test]
    #[expected_failure(abort_code = 6200, location = oracle::oracle_version)]
    public fun test_set_composite_aborts_on_old_price_oracle() {
        let (scenario, clock) = begin();
        set_versions(&mut scenario, CURRENT, OLD);
        set_composite(&mut scenario);
        finish(scenario, clock);
    }

    // A binding made at the current version cannot be removed through an old PriceOracle.
    #[test]
    #[expected_failure(abort_code = 6200, location = oracle::oracle_version)]
    public fun test_remove_composite_aborts_on_old_price_oracle() {
        let (scenario, clock) = begin();
        set_composite(&mut scenario);
        set_versions(&mut scenario, CURRENT, OLD);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            oracle::remove_composite(&cap, &mut price_oracle, LST_ID);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, cap);
        };
        finish(scenario, clock);
    }

    // ------------------------------------------------------------------ dual-object migration

    // Every price read through an old PriceOracle is refused (6200).
    #[test]
    #[expected_failure(abort_code = 6200, location = oracle::oracle_version)]
    public fun test_old_price_oracle_rejects_price_read() {
        let (scenario, clock) = begin();
        set_versions(&mut scenario, OLD, OLD);
        read_price(&mut scenario, &clock, 0);
        finish(scenario, clock);
    }

    // The two-source update route is refused on an old OracleConfig.
    #[test]
    #[expected_failure(abort_code = 6200, location = oracle::oracle_version)]
    public fun test_old_oracle_config_rejects_pipeline_update() {
        let (scenario, clock) = begin();
        clock::increment_for_testing(&mut clock, DAY);
        set_versions(&mut scenario, OLD, CURRENT);
        pipeline_update(&mut scenario, &clock, 1_200000);
        finish(scenario, clock);
    }

    // With the config migrated but the PriceOracle left behind, the same update is refused when it
    // writes the price.
    #[test]
    #[expected_failure(abort_code = 6200, location = oracle::oracle_version)]
    public fun test_old_price_oracle_rejects_pipeline_update() {
        let (scenario, clock) = begin();
        clock::increment_for_testing(&mut clock, DAY);
        set_versions(&mut scenario, CURRENT, OLD);
        pipeline_update(&mut scenario, &clock, 1_200000);
        finish(scenario, clock);
    }

    // The test-only price setter goes through the same PriceOracle version check.
    #[test]
    #[expected_failure(abort_code = 6200, location = oracle::oracle_version)]
    public fun test_old_price_oracle_rejects_test_price_setter() {
        let (scenario, clock) = begin();
        set_versions(&mut scenario, OLD, OLD);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let feeder = test_scenario::take_from_sender<OracleFeederCap>(&scenario);
            oracle::update_token_price_for_testing(&feeder, &clock, &mut price_oracle, 0, 1_200000);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, feeder);
        };
        finish(scenario, clock);
    }

    // A PriceOracle (and OracleConfig) one version ahead of this package (6 vs 5): the version check
    // refuses the price write.
    #[test]
    #[expected_failure(abort_code = 6200, location = oracle::oracle_version)]
    public fun test_price_oracle_ahead_of_package_rejects_price_write() {
        let (scenario, clock) = begin();
        set_versions(&mut scenario, NEWER, NEWER);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let feeder = test_scenario::take_from_sender<OracleFeederCap>(&scenario);
            oracle::update_token_price_for_testing(&feeder, &clock, &mut price_oracle, 0, 1_200000);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, feeder);
        };
        finish(scenario, clock);
    }

    // A price read through a PriceOracle ahead of the package is refused as well.
    #[test]
    #[expected_failure(abort_code = 6200, location = oracle::oracle_version)]
    public fun test_price_oracle_ahead_of_package_rejects_price_read() {
        let (scenario, clock) = begin();
        set_versions(&mut scenario, NEWER, NEWER);
        read_price(&mut scenario, &clock, 0);
        finish(scenario, clock);
    }

    // One oracle_manage::version_migrate call moves both objects from 4 to 5 and changes nothing else;
    // afterwards the pipeline update writes exactly 1.200000 and the read returns it as valid.
    #[test]
    public fun test_dual_migration_keeps_contents_and_serves_updates() {
        let (scenario, clock) = begin();
        clock::increment_for_testing(&mut clock, DAY);
        set_versions(&mut scenario, OLD, OLD);
        let before = contents(&mut scenario);
        migrate(&mut scenario);
        assert_both_current(&mut scenario);
        assert!(contents(&mut scenario) == before, 0);

        pipeline_update(&mut scenario, &clock, 1_200000);
        let (valid, price, decimal) = read_price(&mut scenario, &clock, 0);
        assert!(valid == true, 1);
        assert!(price == 1_200000, 2);
        assert!(decimal == 6, 3);
        finish(scenario, clock);
    }

    // ------------------------------------------------------------------ retired entry

    // The retired oracle::version_migrate entry is an abort-0 stub, also with the admin cap and a
    // PriceOracle at version 4.
    #[test]
    #[expected_failure(abort_code = 0, location = oracle::oracle)]
    public fun test_retired_oracle_version_migrate_entry_aborts_0() {
        let (scenario, clock) = begin();
        set_versions(&mut scenario, OLD, OLD);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            oracle::version_migrate(&cap, &mut price_oracle);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, cap);
        };
        finish(scenario, clock);
    }

    // ------------------------------------------------------------------ migration replay rules

    // Oracle migration accepts a same-version repeat and changes nothing.
    #[test]
    public fun test_dual_migration_same_version_repeat_is_a_no_op() {
        let (scenario, clock) = begin();
        set_composite(&mut scenario);
        let before = contents(&mut scenario);
        migrate(&mut scenario);
        migrate(&mut scenario);
        assert_both_current(&mut scenario);
        assert!(contents(&mut scenario) == before, 0);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            assert!(oracle::is_composite(&price_oracle, LST_ID) == true, 1);
            assert!(oracle::composite_ratio_id(&price_oracle, LST_ID) == RATIO_ID, 2);
            test_scenario::return_shared(price_oracle);
        };
        finish(scenario, clock);
    }

    // A partially migrated pair (config at 5, PriceOracle at 4) is completed by the same entry.
    #[test]
    public fun test_dual_migration_completes_a_half_migrated_pair() {
        let (scenario, clock) = begin();
        set_versions(&mut scenario, CURRENT, OLD);
        migrate(&mut scenario);
        assert_both_current(&mut scenario);
        finish(scenario, clock);
    }

    // An OracleConfig ahead of this package is never moved backwards (6201).
    #[test]
    #[expected_failure(abort_code = 6201, location = oracle::config)]
    public fun test_dual_migration_rejects_newer_config() {
        let (scenario, clock) = begin();
        set_versions(&mut scenario, NEWER, CURRENT);
        migrate(&mut scenario);
        finish(scenario, clock);
    }

    // A PriceOracle ahead of this package is never moved backwards (6201).
    #[test]
    #[expected_failure(abort_code = 6201, location = oracle::oracle)]
    public fun test_dual_migration_rejects_newer_price_oracle() {
        let (scenario, clock) = begin();
        set_versions(&mut scenario, CURRENT, NEWER);
        migrate(&mut scenario);
        finish(scenario, clock);
    }

    // ------------------------------------------------------------------ lazy composite tables

    // A PriceOracle migrated from version 4 has no composite
    // tables; after migration set_composite adds COMPOSITE_KEY / RATIO_KEY with exactly the one binding,
    // every Price row and every config row reads back byte for byte, and the LST reads at own x ratio.
    #[test]
    public fun test_migrated_price_oracle_lazily_adds_composite_tables() {
        let (scenario, clock) = begin();
        set_versions(&mut scenario, OLD, OLD);
        let before = contents(&mut scenario);
        migrate(&mut scenario);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            assert!(oracle::is_composite(&price_oracle, LST_ID) == false, 0);
            assert!(oracle::is_ratio(&price_oracle, RATIO_ID) == false, 1);
            test_scenario::return_shared(price_oracle);
        };
        set_composite(&mut scenario);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            assert!(oracle::is_composite(&price_oracle, LST_ID) == true, 2);
            assert!(oracle::composite_ratio_id(&price_oracle, LST_ID) == RATIO_ID, 3);
            assert!(oracle::is_ratio(&price_oracle, RATIO_ID) == true, 4);
            assert!(oracle::is_composite(&price_oracle, 0) == false, 5);
            assert!(oracle::is_ratio(&price_oracle, 0) == false, 6);
            assert!(oracle::is_ratio(&price_oracle, LST_ID) == false, 7);
            test_scenario::return_shared(price_oracle);
        };
        assert!(contents(&mut scenario) == before, 8);
        let (valid, price, decimal) = read_price(&mut scenario, &clock, LST_ID);
        assert!(valid == true, 9);
        assert!(price == LST_COMPOSITE_PRICE, 10);
        assert!(decimal == 9, 11);
        let (ratio_valid, ratio_value, _) = read_price(&mut scenario, &clock, RATIO_ID);
        assert!(ratio_valid == false, 12);
        assert!(ratio_value == RATIO_PRICE, 13);
        finish(scenario, clock);
    }
}
