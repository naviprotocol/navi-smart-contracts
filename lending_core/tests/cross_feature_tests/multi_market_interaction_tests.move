// Verifies that markets are economically isolated: interest accrual in one
// market must not move indexes, rates, timestamps, or treasury in another
// market holding the same coin type, and the same user's positions are
// tracked independently per market.
//
// Reserve parameters (same in both markets, mirroring multi_market_tests):
//   optimal 50%, multiplier 12.8%, jump 300%, reserve_factor 20%
#[test_only]
module lending_core::multi_market_interaction_tests {
    use sui::clock::{Self, Clock};
    use sui::sui::SUI;
    use sui::test_scenario::{Self, Scenario};

    use lending_core::manage;
    use lending_core::lending;
    use lending_core::pool::{Self, PoolAdminCap};
    use lending_core::storage::{Self, Storage, StorageAdminCap};

    const ADMIN: address = @0xAD;
    const USER: address = @0x123;

    const RAY: u256 = 1_000000000_000000000_000000000;

    const ONE_YEAR_MS: u64 = 31536000000;

    // utilization 50% (== optimal, jump branch with zero excess):
    // borrow rate = 0.5 * 12.8% = 6.4%, supply rate = 6.4% * 0.5 * 0.8 = 2.56%
    const M0_BORROW_RATE: u256 = 64000000000000000000000000;
    const M0_SUPPLY_RATE: u256 = 25600000000000000000000000;
    const M0_EXPECTED_BORROW_INDEX: u256 = 1066089817478563174248688000;
    const M0_EXPECTED_SUPPLY_INDEX: u256 = 1025600000000000000000000000;
    const M0_EXPECTED_TREASURY_SCALED: u256 = 644401497;

    #[test_only]
    fun create_sui_reserve(
        storage_admin_cap: &StorageAdminCap,
        pool_admin_cap: &PoolAdminCap,
        clock: &Clock,
        storage: &mut Storage,
        scenario: &mut Scenario
    ) {
        storage::init_reserve_without_metadata_for_testing<SUI>(
            storage_admin_cap, pool_admin_cap, clock, storage,
            0,     // oracle_id
            false, // is_isolated
            10000000000000000000000000000000000000000000000, // supply cap
            900000000000000000000000000,  // borrow cap 90%
            0,                            // base rate
            500000000000000000000000000,  // optimal utilization 50%
            128000000000000000000000000,  // multiplier 12.8%
            3000000000000000000000000000, // jump 300%
            200000000000000000000000000,  // reserve factor 20%
            600000000000000000000000000,  // ltv 60%
            100000000000000000000000000,  // treasury factor 10%
            350000000000000000000000000,  // liquidation ratio 35%
            50000000000000000000000000,   // liquidation bonus 5%
            850000000000000000000000000,  // liquidation threshold 85%
            9,
            test_scenario::ctx(scenario)
        );
    }

    // Two markets, SUI reserve in both; only market 0 has borrow activity.
    // Returns nothing: markets are shared, disambiguated by market id.
    #[test_only]
    fun setup_two_markets(scenario: &mut Scenario, clock: &Clock) {
        test_scenario::next_tx(scenario, ADMIN);
        {
            storage::init_for_testing(test_scenario::ctx(scenario));
            pool::init_for_testing(test_scenario::ctx(scenario));
        };

        test_scenario::next_tx(scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(scenario);

            create_sui_reserve(&storage_admin_cap, &pool_admin_cap, clock, &mut storage, scenario);
            manage::create_new_market(&storage_admin_cap, &mut storage, test_scenario::ctx(scenario));

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(scenario, storage_admin_cap);
            test_scenario::return_to_sender(scenario, pool_admin_cap);
        };

        test_scenario::next_tx(scenario, ADMIN);
        {
            let s1 = test_scenario::take_shared<Storage>(scenario);
            let s2 = test_scenario::take_shared<Storage>(scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(scenario);

            let (m0, m1) = if (storage::get_market_id(&s1) == 0) (s1, s2) else (s2, s1);

            create_sui_reserve(&storage_admin_cap, &pool_admin_cap, clock, &mut m1, scenario);

            // Market 0: 100 SUI supplied, 50 SUI borrowed, model rates set
            storage::increase_supply_balance_for_testing(&mut m0, 0, USER, 100_000000000);
            storage::increase_borrow_balance_for_testing(&mut m0, 0, USER, 50_000000000);
            storage::update_interest_rate_for_testing(&mut m0, 0, M0_BORROW_RATE, M0_SUPPLY_RATE);

            // Market 1: same coin, supply only, no borrows
            storage::increase_supply_balance_for_testing(&mut m1, 0, USER, 100_000000000);

            test_scenario::return_shared(m0);
            test_scenario::return_shared(m1);
            test_scenario::return_to_sender(scenario, storage_admin_cap);
            test_scenario::return_to_sender(scenario, pool_admin_cap);
        };
    }

    // A year of accrual driven through the real update path touches market 0
    // exactly as the rate model predicts and leaves market 1 untouched
    #[test]
    public fun test_interest_accrual_is_isolated_between_markets() {
        let scenario = test_scenario::begin(ADMIN);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        setup_two_markets(&mut scenario, &clock);

        clock::increment_for_testing(&mut clock, ONE_YEAR_MS);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let (m0, m1) = if (storage::get_market_id(&s1) == 0) (s1, s2) else (s2, s1);

            lending::update_state_of_all(&clock, &mut m0);
            lending::update_state_of_all(&clock, &mut m1);

            // Market 0 accrued exactly per the model
            let (m0_supply_index, m0_borrow_index) = storage::get_index(&mut m0, 0);
            assert!(m0_borrow_index == M0_EXPECTED_BORROW_INDEX, 0);
            assert!(m0_supply_index == M0_EXPECTED_SUPPLY_INDEX, 1);
            assert!(storage::get_treasury_balance(&m0, 0) == M0_EXPECTED_TREASURY_SCALED, 2);

            // Market 1 holds the same coin but stays exactly at RAY
            let (m1_supply_index, m1_borrow_index) = storage::get_index(&mut m1, 0);
            assert!(m1_supply_index == RAY, 3);
            assert!(m1_borrow_index == RAY, 4);
            assert!(storage::get_treasury_balance(&m1, 0) == 0, 5);
            let (m1_supply_rate, m1_borrow_rate) = storage::get_current_rate(&mut m1, 0);
            assert!(m1_supply_rate == 0 && m1_borrow_rate == 0, 6);

            // Both markets did observe the update (timestamps advanced)
            assert!(storage::get_last_update_timestamp(&m0, 0) == ONE_YEAR_MS, 7);
            assert!(storage::get_last_update_timestamp(&m1, 0) == ONE_YEAR_MS, 8);

            test_scenario::return_shared(m0);
            test_scenario::return_shared(m1);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(clock);
    }

    // The same user's balances in the two markets never mix: market 0
    // carries interest-bearing positions while market 1 stays flat
    #[test]
    public fun test_user_positions_tracked_independently_per_market() {
        let scenario = test_scenario::begin(ADMIN);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        setup_two_markets(&mut scenario, &clock);

        clock::increment_for_testing(&mut clock, ONE_YEAR_MS);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let (m0, m1) = if (storage::get_market_id(&s1) == 0) (s1, s2) else (s2, s1);

            lending::update_state_of_all(&clock, &mut m0);
            lending::update_state_of_all(&clock, &mut m1);

            // Scaled balances are per-market
            let (m0_supply, m0_borrow) = storage::get_user_balance(&mut m0, 0, USER);
            assert!(m0_supply == 100_000000000 && m0_borrow == 50_000000000, 0);
            let (m1_supply, m1_borrow) = storage::get_user_balance(&mut m1, 0, USER);
            assert!(m1_supply == 100_000000000 && m1_borrow == 0, 1);

            // Value of the m0 position grew with the m0 indexes; the m1
            // position of the same user and coin did not move
            let (m0_supply_index, m0_borrow_index) = storage::get_index(&mut m0, 0);
            let m0_supply_value = lending_core::ray_math::ray_mul(m0_supply, m0_supply_index);
            let m0_borrow_value = lending_core::ray_math::ray_mul(m0_borrow, m0_borrow_index);
            assert!(m0_supply_value == 102_560000000, 2);
            assert!(m0_borrow_value == 53_304490874, 3);

            let (m1_supply_index, _) = storage::get_index(&mut m1, 0);
            assert!(lending_core::ray_math::ray_mul(m1_supply, m1_supply_index) == 100_000000000, 4);

            test_scenario::return_shared(m0);
            test_scenario::return_shared(m1);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(clock);
    }
}
