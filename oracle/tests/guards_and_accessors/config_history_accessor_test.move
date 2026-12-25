// The public History accessors config::get_history_price_from_feed, get_price_from_history and
// get_updated_time_from_history: exact values before and after one successful pipeline write.
//
// Fixture: oracle_global::init_protocol (one ORACLE_SUI_TEST feed, oracle id 0, decimal 6,
// max_timestamp_diff 60000, thresholds 1000/2000, span 2000, price bounds [10^5, 10^7],
// historical_price_ttl 60000, Pyth primary and Supra secondary).
#[test_only]
module oracle::config_history_accessor_test {
    use std::vector;
    use sui::clock;
    use sui::test_scenario;

    use oracle::oracle::{PriceOracle};
    use oracle::oracle_pro;
    use oracle::config::{Self, OracleConfig};
    use oracle::oracle_global as global;

    const OWNER: address = @0xA;
    const UPDATE_TIME: u64 = 86_400_000;
    const PRICE: u256 = 1_000_001;
    // Status code of update_single_price_for_testing_non_abort when PriceOracle was written.
    const WRITTEN: u8 = 0;

    // History is (0, 0) on a fresh feed; after a written update it holds the final price and the
    // clock time of the write, and the tuple accessor agrees with the two field accessors.
    #[test]
    fun test_history_accessors_read_zero_before_and_exact_values_after_a_write() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);
        test_scenario::next_tx(&mut scenario, OWNER);

        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
        let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
        let feed_id = *vector::borrow(&config::get_vec_feeds(&cfg), 0);

        let before = config::get_history_price_from_feed(config::get_price_feed(&cfg, feed_id));
        assert!(config::get_price_from_history(&before) == 0, 1);
        assert!(config::get_updated_time_from_history(&before) == 0, 2);
        // History has copy + store but no drop.
        std::unit_test::destroy(before);

        clock::set_for_testing(&mut clock, UPDATE_TIME);
        let code = oracle_pro::update_single_price_for_testing_non_abort(
            &clock, &mut cfg, &mut price_oracle, PRICE, UPDATE_TIME, PRICE, UPDATE_TIME, feed_id
        );
        assert!(code == WRITTEN, 3);

        let feed = config::get_price_feed(&cfg, feed_id);
        let after = config::get_history_price_from_feed(feed);
        assert!(config::get_price_from_history(&after) == PRICE, 4);
        assert!(config::get_updated_time_from_history(&after) == UPDATE_TIME, 5);
        std::unit_test::destroy(after);
        let (tuple_price, tuple_time) = config::get_history_price_data_from_feed(feed);
        assert!(tuple_price == PRICE, 6);
        assert!(tuple_time == UPDATE_TIME, 7);

        test_scenario::return_shared(price_oracle);
        test_scenario::return_shared(cfg);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }
}
