// init_reserve rejects oracle ids in the ratio range 200..=255.
#[test_only]
module lending_core::reserve_oracle_id_range_tests {
    use sui::clock;
    use sui::coin::CoinMetadata;
    use sui::test_scenario::{Self, Scenario};

    use lending_core::pool::{Self, PoolAdminCap};
    use lending_core::storage::{Self, Storage, StorageAdminCap};
    use lending_core::usdt_test::{Self, USDT_TEST};

    const OWNER: address = @0xA;

    fun setup(scenario: &mut Scenario) {
        test_scenario::next_tx(scenario, OWNER);
        {
            pool::init_for_testing(test_scenario::ctx(scenario));
            storage::init_for_testing(test_scenario::ctx(scenario));
            usdt_test::init_for_testing(test_scenario::ctx(scenario));
        };
    }

    fun init_usdt_reserve(scenario: &mut Scenario, oracle_id: u8) {
        test_scenario::next_tx(scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(scenario));
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(scenario);
            let metadata = test_scenario::take_immutable<CoinMetadata<USDT_TEST>>(scenario);

            storage::init_reserve<USDT_TEST>(
                &storage_admin_cap,
                &pool_admin_cap,
                &clock,
                &mut storage,
                oracle_id,
                false,                                                // is_isolated
                20000000_000000000_000000000000000000000000000,       // supply_cap_ceiling
                900000000000000000000000000,                          // borrow_cap_ceiling: 90%
                0,                                                    // base_rate
                800000000000000000000000000,                          // optimal_utilization: 80%
                50000000000000000000000000,                           // multiplier: 5%
                1090000000000000000000000000,                         // jump_rate_multiplier: 109%
                70000000000000000000000000,                           // reserve_factor: 7%
                800000000000000000000000000,                          // ltv: 80%
                100000000000000000000000000,                          // treasury_factor: 10%
                350000000000000000000000000,                          // liquidation_ratio: 35%
                50000000000000000000000000,                           // liquidation_bonus: 5%
                850000000000000000000000000,                          // liquidation_threshold: 85%
                &metadata,
                test_scenario::ctx(scenario)
            );

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(storage);
            test_scenario::return_immutable(metadata);
            test_scenario::return_to_sender(scenario, pool_admin_cap);
            test_scenario::return_to_sender(scenario, storage_admin_cap);
        };
    }

    // Asserts the market holds exactly one reserve and returns its oracle id.
    fun only_reserve_oracle_id(scenario: &mut Scenario): u8 {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        assert!(storage::get_reserves_count(&storage) == 1, 0);
        let oracle_id = storage::get_oracle_id(&storage, 0);
        test_scenario::return_shared(storage);
        oracle_id
    }

    #[test]
    public fun test_init_reserve_oracle_id_0_allowed() {
        let scenario = test_scenario::begin(OWNER);
        setup(&mut scenario);
        init_usdt_reserve(&mut scenario, 0);
        assert!(only_reserve_oracle_id(&mut scenario) == 0, 1);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_init_reserve_oracle_id_199_allowed() {
        let scenario = test_scenario::begin(OWNER);
        setup(&mut scenario);
        init_usdt_reserve(&mut scenario, 199);
        assert!(only_reserve_oracle_id(&mut scenario) == 199, 1);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_init_reserve_oracle_id_200_aborts() {
        let scenario = test_scenario::begin(OWNER);
        setup(&mut scenario);
        init_usdt_reserve(&mut scenario, 200);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_init_reserve_oracle_id_210_aborts() {
        let scenario = test_scenario::begin(OWNER);
        setup(&mut scenario);
        init_usdt_reserve(&mut scenario, 210);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_init_reserve_oracle_id_255_aborts() {
        let scenario = test_scenario::begin(OWNER);
        setup(&mut scenario);
        init_usdt_reserve(&mut scenario, 255);
        test_scenario::end(scenario);
    }
}
