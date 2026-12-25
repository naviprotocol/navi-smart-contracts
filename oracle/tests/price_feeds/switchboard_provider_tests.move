// The deprecated Switchboard provider: the adaptor functions are abort stubs, and a feed that holds a
// Switchboard provider config (built with the test-only
// config::new_oracle_provider_config_for_testing) is switched to Pyth and Supra by the admin.
#[test_only]
module oracle::switchboard_provider_tests {
    use std::ascii;
    use std::string;
    use std::vector;
    use sui::clock::{Self, Clock};
    use sui::object;
    use sui::sui::SUI;
    use sui::test_scenario::{Self, Scenario};

    use switchboard::aggregator::{Self, Aggregator};
    use switchboard::decimal;

    use oracle::adaptor_switchboard;
    use oracle::config::{Self, OracleConfig, SetOracleProvider};
    use oracle::oracle::{Self, OracleAdminCap, PriceOracle, PriceUpdated};
    use oracle::oracle_manage;
    use oracle::oracle_pro;
    use oracle::oracle_provider;
    use oracle::price_feed_test_helpers as helpers;

    const OWNER: address = @0xA;

    const ORACLE_ID: u8 = 0;
    const DECIMAL: u8 = 9;
    const REGISTERED_PRICE: u256 = 950_000_000;
    const REG_TIME: u64 = 1_000;
    const MAX_TIMESTAMP_DIFF: u64 = 60_000;
    const THRESHOLD1: u64 = 100;
    const THRESHOLD2: u64 = 200;
    const MAX_DURATION: u64 = 10_000;
    const SPAN: u64 = 1_000;
    const MAX_PRICE: u256 = 2_000_000_000;
    const MIN_PRICE: u256 = 500_000_000;
    const TTL: u64 = 1_000;
    const SWITCHBOARD_PAIR_ID: vector<u8> = x"0101010101010101010101010101010101010101010101010101010101010101";
    const PYTH_PAIR_ID: vector<u8> = x"1111111111111111111111111111111111111111111111111111111111111111";
    const SUPRA_PAIR: u32 = 90;
    // After the cutover both sources report the same value; deviation 0 is normal.
    const CUTOVER_PRICE: u256 = 1_000_000_000;
    const CUTOVER_TIME: u64 = 100_000;

    // An Aggregator with a current result, built with the Switchboard package's test-only
    // constructor and setter (valid parameters: 32-byte feed hash, positive sample size,
    // staleness, variance and responses).
    fun new_valid_aggregator(scenario: &mut Scenario): Aggregator {
        let agg = aggregator::new_aggregator(
            aggregator::example_queue_id(),
            string::utf8(b"SUI/USD"),
            OWNER,
            x"0202020202020202020202020202020202020202020202020202020202020202",
            1,
            60,
            1,
            1,
            REG_TIME,
            test_scenario::ctx(scenario),
        );
        let value = decimal::new(1_234_000_000_000_000_000, false);
        aggregator::set_current_value(&mut agg, value, REG_TIME, REG_TIME, REG_TIME, value, value, decimal::zero(), decimal::zero(), value);
        agg
    }

    // get_price_native.
    #[test]
    #[expected_failure(abort_code = 0, location = oracle::adaptor_switchboard)]
    fun test_switchboard_get_price_native_aborts() {
        let scenario = test_scenario::begin(OWNER);
        let agg = new_valid_aggregator(&mut scenario);
        assert!(decimal::value(aggregator::result(aggregator::current_result(&agg))) == 1_234_000_000_000_000_000, 1);

        let (_, _, _) = adaptor_switchboard::get_price_native(&agg);

        aggregator::destroy_aggregator(agg);
        test_scenario::end(scenario);
    }

    // get_price_to_target_decimal.
    #[test]
    #[expected_failure(abort_code = 0, location = oracle::adaptor_switchboard)]
    fun test_switchboard_get_price_to_target_decimal_aborts() {
        let scenario = test_scenario::begin(OWNER);
        let agg = new_valid_aggregator(&mut scenario);
        assert!(decimal::value(aggregator::result(aggregator::current_result(&agg))) == 1_234_000_000_000_000_000, 1);

        let (_, _) = adaptor_switchboard::get_price_to_target_decimal(&agg, DECIMAL);

        aggregator::destroy_aggregator(agg);
        test_scenario::end(scenario);
    }

    // get_identifier_to_vector.
    #[test]
    #[expected_failure(abort_code = 0, location = oracle::adaptor_switchboard)]
    fun test_switchboard_get_identifier_to_vector_aborts() {
        let scenario = test_scenario::begin(OWNER);
        let agg = new_valid_aggregator(&mut scenario);
        assert!(aggregator::feed_hash(&agg) == x"0202020202020202020202020202020202020202020202020202020202020202", 1);

        let _ = adaptor_switchboard::get_identifier_to_vector(&agg);

        aggregator::destroy_aggregator(agg);
        test_scenario::end(scenario);
    }

    // get_aggregator_id.
    #[test]
    #[expected_failure(abort_code = 0, location = oracle::adaptor_switchboard)]
    fun test_switchboard_get_aggregator_id_aborts() {
        let scenario = test_scenario::begin(OWNER);
        let agg = new_valid_aggregator(&mut scenario);
        assert!(object::id_to_address(&aggregator::id(&agg)) == object::id_address(&agg), 1);

        let _ = adaptor_switchboard::get_aggregator_id(&agg);

        aggregator::destroy_aggregator(agg);
        test_scenario::end(scenario);
    }

    // PriceOracle with ORACLE_ID registered at REG_TIME and one SUI feed whose only
    // provider config is Switchboard (created through the test-only config path), selected as
    // primary or secondary. Returns (scenario, clock, feed id, config address, PriceOracle address).
    fun setup_switchboard_feed(as_primary: bool): (Scenario, Clock, address, address, address) {
        let scenario = test_scenario::begin(OWNER);
        oracle::init_for_testing(test_scenario::ctx(&mut scenario));
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, REG_TIME);
        test_scenario::next_tx(&mut scenario, OWNER);
        let price_oracle_address;
        {
            let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            price_oracle_address = object::id_address(&price_oracle);
            oracle::register_token_price(&cap, &clock, &mut price_oracle, ORACLE_ID, REGISTERED_PRICE, DECIMAL);
            oracle_manage::create_config(&cap, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, cap);
        };
        test_scenario::next_tx(&mut scenario, OWNER);
        let feed_id;
        let config_address;
        {
            let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            config_address = config::get_config_id_to_address(&cfg);
            oracle_manage::create_price_feed<SUI>(
                &cap, &mut cfg, ORACLE_ID, MAX_TIMESTAMP_DIFF, THRESHOLD1, THRESHOLD2, MAX_DURATION,
                SPAN, MAX_PRICE, MIN_PRICE, TTL, test_scenario::ctx(&mut scenario)
            );
            feed_id = *vector::borrow(&config::get_vec_feeds(&cfg), 0);
            config::new_oracle_provider_config_for_testing(&mut cfg, feed_id, oracle_provider::switchboard_provider(), SWITCHBOARD_PAIR_ID, true);
            if (as_primary) {
                oracle_manage::set_primary_oracle_provider(&cap, &mut cfg, feed_id, oracle_provider::switchboard_provider());
            } else {
                oracle_manage::set_secondary_oracle_provider(&cap, &mut cfg, feed_id, oracle_provider::switchboard_provider());
            };
            test_scenario::return_shared(cfg);
            test_scenario::return_to_sender(&scenario, cap);
        };
        test_scenario::next_tx(&mut scenario, OWNER);
        (scenario, clock, feed_id, config_address, price_oracle_address)
    }

    fun s(bytes: vector<u8>): ascii::String {
        ascii::string(bytes)
    }

    // The feed's primary is Switchboard. The admin adds Pyth and Supra configs and switches primary to
    // Pyth and secondary to Supra: exact SetOracleProvider payloads and provider identity, with the
    // Switchboard config entry unchanged. The next update writes the exact price and timestamp.
    #[test]
    fun test_cutover_from_switchboard_primary_to_pyth_and_supra() {
        let (scenario, clock, feed_id, config_address, po) = setup_switchboard_feed(true);
        {
            let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            let feed = config::get_price_feed(&cfg, feed_id);
            assert!(*config::get_primary_oracle_provider(feed) == oracle_provider::switchboard_provider(), 1);
            assert!(oracle_provider::is_empty(config::get_secondary_oracle_provider(feed)) == true, 2);

            oracle_manage::create_pyth_oracle_provider_config(&cap, &mut cfg, feed_id, PYTH_PAIR_ID, true);
            oracle_manage::create_supra_oracle_provider_config(&cap, &mut cfg, feed_id, SUPRA_PAIR, true);
            oracle_manage::set_primary_oracle_provider(&cap, &mut cfg, feed_id, oracle_provider::pyth_provider());
            oracle_manage::set_secondary_oracle_provider(&cap, &mut cfg, feed_id, oracle_provider::supra_provider());

            helpers::assert_events<SetOracleProvider>(vector[
                helpers::set_oracle_provider_bytes(config_address, feed_id, true, s(b"PythOracleProvider"), s(b"SwitchboardOracleProvider")),
                helpers::set_oracle_provider_bytes(config_address, feed_id, false, s(b"SupraOracleProvider"), s(b"")),
            ], 10);
            let feed = config::get_price_feed(&cfg, feed_id);
            assert!(*config::get_primary_oracle_provider(feed) == oracle_provider::pyth_provider(), 20);
            assert!(*config::get_secondary_oracle_provider(feed) == oracle_provider::supra_provider(), 21);
            assert!(config::is_secondary_oracle_available(feed) == true, 22);
            let legacy = config::get_oracle_provider_config(&cfg, feed_id, oracle_provider::switchboard_provider());
            assert!(config::is_oracle_provider_config_enable(legacy) == true, 23);
            assert!(config::get_pair_id_from_oracle_provider_config(legacy) == SWITCHBOARD_PAIR_ID, 24);
            assert!(config::get_pair_id(&cfg, feed_id, oracle_provider::pyth_provider()) == PYTH_PAIR_ID, 25);
            test_scenario::return_shared(cfg);
            test_scenario::return_to_sender(&scenario, cap);
        };
        test_scenario::next_tx(&mut scenario, OWNER);

        clock::set_for_testing(&mut clock, CUTOVER_TIME);
        {
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let code = oracle_pro::update_single_price_for_testing_non_abort(
                &clock, &mut cfg, &mut price_oracle, CUTOVER_PRICE, CUTOVER_TIME, CUTOVER_PRICE, CUTOVER_TIME, feed_id
            );
            assert!(code == 0, 30);
            helpers::assert_one_event<PriceUpdated>(
                helpers::price_updated_bytes(po, ORACLE_ID, CUTOVER_PRICE, REGISTERED_PRICE, CUTOVER_TIME, REG_TIME), 31);
            helpers::assert_price_exact(&mut scenario, &price_oracle, ORACLE_ID, CUTOVER_PRICE, DECIMAL, CUTOVER_TIME, 33);
            let (history_price, history_time) = config::get_history_price_data_from_feed(config::get_price_feed(&cfg, feed_id));
            assert!(history_price == CUTOVER_PRICE, 40);
            assert!(history_time == CUTOVER_TIME, 41);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(cfg);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // The feed's secondary is Switchboard. Switching it to Supra through
    // set_secondary_oracle_provider emits the exact event.
    #[test]
    fun test_cutover_from_switchboard_secondary_to_supra() {
        let (scenario, clock, feed_id, config_address, _po) = setup_switchboard_feed(false);
        {
            let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            oracle_manage::create_pyth_oracle_provider_config(&cap, &mut cfg, feed_id, PYTH_PAIR_ID, true);
            oracle_manage::set_primary_oracle_provider(&cap, &mut cfg, feed_id, oracle_provider::pyth_provider());
            let feed = config::get_price_feed(&cfg, feed_id);
            assert!(*config::get_secondary_oracle_provider(feed) == oracle_provider::switchboard_provider(), 1);
            assert!(config::is_secondary_oracle_available(feed) == true, 2);
            test_scenario::return_shared(cfg);
            test_scenario::return_to_sender(&scenario, cap);
        };
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            oracle_manage::create_supra_oracle_provider_config(&cap, &mut cfg, feed_id, SUPRA_PAIR, true);
            oracle_manage::set_secondary_oracle_provider(&cap, &mut cfg, feed_id, oracle_provider::supra_provider());
            helpers::assert_one_event<SetOracleProvider>(
                helpers::set_oracle_provider_bytes(config_address, feed_id, false, s(b"SupraOracleProvider"), s(b"SwitchboardOracleProvider")), 10);
            let feed = config::get_price_feed(&cfg, feed_id);
            assert!(*config::get_primary_oracle_provider(feed) == oracle_provider::pyth_provider(), 12);
            assert!(*config::get_secondary_oracle_provider(feed) == oracle_provider::supra_provider(), 13);
            test_scenario::return_shared(cfg);
            test_scenario::return_to_sender(&scenario, cap);
        };
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }
}
