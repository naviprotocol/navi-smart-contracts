// Shared test-only helpers for the price feed tests.
// Expected event encodings are built field by field in declaration order (see the struct
// definitions in oracle/sources/oracle.move and oracle/sources/config.move); nothing here reads
// an expected value back from the contract.
#[test_only]
module oracle::price_feed_test_helpers {
    use std::ascii::String;
    use std::bcs;
    use std::vector;
    use sui::clock;
    use sui::event;
    use sui::test_scenario::{Self, Scenario};

    use oracle::oracle::{Self, PriceOracle};

    // oracle_constants::default_update_interval() (oracle_constants.move:30); init_for_testing
    // stores it in PriceOracle.update_interval.
    const UPDATE_INTERVAL: u64 = 30_000;

    // Pins the complete stored Price tuple of `oracle_id`: value and decimal exactly, and the
    // timestamp exactly through the read-side validity window of oracle::get_token_price
    // (`now - timestamp <= update_interval`): valid at timestamp + 30000 and invalid at
    // timestamp + 30001 holds only for that one timestamp (and update_interval == 30000).
    // Uses its own probe clocks, so the caller's clock does not move.
    // Uses assert codes code .. code + 5.
    public fun assert_price_exact(
        scenario: &mut Scenario,
        price_oracle: &PriceOracle,
        oracle_id: u8,
        value: u256,
        decimal: u8,
        timestamp: u64,
        code: u64,
    ) {
        let probe = clock::create_for_testing(test_scenario::ctx(scenario));
        clock::set_for_testing(&mut probe, timestamp + UPDATE_INTERVAL);
        let (valid, stored_value, stored_decimal) = oracle::get_token_price(&probe, price_oracle, oracle_id);
        assert!(valid == true, code);
        assert!(stored_value == value, code + 1);
        assert!(stored_decimal == decimal, code + 2);
        clock::set_for_testing(&mut probe, timestamp + UPDATE_INTERVAL + 1);
        let (valid_after, value_after, decimal_after) = oracle::get_token_price(&probe, price_oracle, oracle_id);
        assert!(valid_after == false, code + 3);
        assert!(value_after == value, code + 4);
        assert!(decimal_after == decimal, code + 5);
        clock::destroy_for_testing(probe);
    }

    // Asserts that exactly one event of type T was emitted so far in the current transaction
    // and that its BCS encoding equals `expected`. Uses assert codes code, code + 1.
    public fun assert_one_event<T: copy + drop>(expected: vector<u8>, code: u64) {
        let evs = event::events_by_type<T>();
        assert!(vector::length(&evs) == 1, code);
        assert!(bcs::to_bytes(vector::borrow(&evs, 0)) == expected, code + 1);
    }

    // Asserts that the events of type T emitted so far in the current transaction are exactly
    // `expected`, in order. Uses assert codes code .. code + n.
    public fun assert_events<T: copy + drop>(expected: vector<vector<u8>>, code: u64) {
        let evs = event::events_by_type<T>();
        let n = vector::length(&expected);
        assert!(vector::length(&evs) == n, code);
        let i = 0;
        while (i < n) {
            assert!(bcs::to_bytes(vector::borrow(&evs, i)) == *vector::borrow(&expected, i), code + 1 + i);
            i = i + 1;
        };
    }

    // Asserts that no event of type T was emitted so far in the current transaction.
    public fun assert_no_event<T: copy + drop>(code: u64) {
        assert!(vector::length(&event::events_by_type<T>()) == 0, code);
    }

    // oracle::PriceUpdated { price_oracle: address, id: u8, price: u256, last_price: u256,
    //                        update_at: u64, last_update_at: u64 }
    public fun price_updated_bytes(
        price_oracle: address,
        id: u8,
        price: u256,
        last_price: u256,
        update_at: u64,
        last_update_at: u64,
    ): vector<u8> {
        let b = bcs::to_bytes(&price_oracle);
        vector::append(&mut b, bcs::to_bytes(&id));
        vector::append(&mut b, bcs::to_bytes(&price));
        vector::append(&mut b, bcs::to_bytes(&last_price));
        vector::append(&mut b, bcs::to_bytes(&update_at));
        vector::append(&mut b, bcs::to_bytes(&last_update_at));
        b
    }

    // config::PriceFeedSetPriceDiffThreshold1 { config: address, feed_id: address, value: u64,
    //                                           before_value: u64 }
    public fun threshold1_set_bytes(config: address, feed_id: address, value: u64, before_value: u64): vector<u8> {
        config_feed_u64_pair_bytes(config, feed_id, value, before_value)
    }

    // config::PriceFeedSetPriceDiffThreshold2 { config: address, feed_id: address, value: u64,
    //                                           before_value: u64 }
    public fun threshold2_set_bytes(config: address, feed_id: address, value: u64, before_value: u64): vector<u8> {
        config_feed_u64_pair_bytes(config, feed_id, value, before_value)
    }

    fun config_feed_u64_pair_bytes(config: address, feed_id: address, value: u64, before_value: u64): vector<u8> {
        let b = bcs::to_bytes(&config);
        vector::append(&mut b, bcs::to_bytes(&feed_id));
        vector::append(&mut b, bcs::to_bytes(&value));
        vector::append(&mut b, bcs::to_bytes(&before_value));
        b
    }

    // config::PriceFeedCreated { sender: address, config: address, feed_id: address }
    public fun price_feed_created_bytes(sender: address, config: address, feed_id: address): vector<u8> {
        let b = bcs::to_bytes(&sender);
        vector::append(&mut b, bcs::to_bytes(&config));
        vector::append(&mut b, bcs::to_bytes(&feed_id));
        b
    }

    // config::PriceFeedDiffThreshold2TimerUpdated { feed_id: address, updated_at: u64 }
    public fun timer_updated_bytes(feed_id: address, updated_at: u64): vector<u8> {
        let b = bcs::to_bytes(&feed_id);
        vector::append(&mut b, bcs::to_bytes(&updated_at));
        b
    }

    // config::PriceFeedDiffThreshold2TimerReset { feed_id: address, started_at: u64 }
    public fun timer_reset_bytes(feed_id: address, started_at: u64): vector<u8> {
        let b = bcs::to_bytes(&feed_id);
        vector::append(&mut b, bcs::to_bytes(&started_at));
        b
    }

    // config::SetOracleProvider { config: address, feed_id: address, is_primary: bool,
    //                             provider: String, before_provider: String }
    public fun set_oracle_provider_bytes(
        config: address,
        feed_id: address,
        is_primary: bool,
        provider: String,
        before_provider: String,
    ): vector<u8> {
        let b = bcs::to_bytes(&config);
        vector::append(&mut b, bcs::to_bytes(&feed_id));
        vector::append(&mut b, bcs::to_bytes(&is_primary));
        vector::append(&mut b, bcs::to_bytes(&provider));
        vector::append(&mut b, bcs::to_bytes(&before_provider));
        b
    }
}
