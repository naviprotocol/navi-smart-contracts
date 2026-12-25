#[test_only]
module lending_core::borrow_weight_tests_v2 {
    use sui::test_scenario;
    use lending_core::emode_base_setup::{initial_protocol};
    use lending_core::manage;
    use lending_core::storage::{Self, Storage, StorageAdminCap};
    use lending_core::logic;
    use lending_core::incentive_v3_util;
    use lending_core::usdc_test::USDC_TEST;
    use lending_core::usdt_test::USDT_TEST;
    use oracle::oracle::{PriceOracle};
    use sui::clock::{Self};
    use lending_core::constants;
    use lending_core::dynamic_calculator;
    use lending_core::pool::{Pool};

    const OWNER: address = @0xA;
    const USER_1: address = @0xB;
    const RAY: u256 = 1_000_000_000_000_000_000_000_000_000;

    // ==================== 1. Admin & Storage Tests ====================

    #[test]
    public fun test_set_remove_borrow_weight() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // Default weight is benchmark (10000)
            assert!(storage::get_borrow_weight(&storage, 1) == constants::percentage_benchmark(), 0);

            // Set weight to 150% (15000)
            manage::set_borrow_weight(&storage_admin_cap, &mut storage, 1, 15000);
            assert!(storage::get_borrow_weight(&storage, 1) == 15000, 1);

            // Remove weight
            manage::remove_borrow_weight(&storage_admin_cap, &mut storage, 1);
            assert!(storage::get_borrow_weight(&storage, 1) == constants::percentage_benchmark(), 2);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // ==================== 2. Health Factor Impact Tests ====================

    #[test]
    public fun test_borrow_weight_impact_on_health_factor() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true, true);
        };

        // USER_1: Deposit 100 USDC, Borrow 50 USDT
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER_1, 1, 100_000_000, &_clock);
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, USER_1, 2, 50_000_000, &_clock);

        let hf_default = 0;
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            hf_default = logic::user_health_factor(&_clock, &mut storage, &price_oracle, USER_1);
            
            // Verify default HF is healthy
            assert!(hf_default > RAY, 0);
            
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        // Set USDT (Asset 2) borrow weight to 200% (20000)
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            manage::set_borrow_weight(&storage_admin_cap, &mut storage, 2, 20000);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let hf_weighted = logic::user_health_factor(&_clock, &mut storage, &price_oracle, USER_1);
            
            // With 200% weight, effective debt doubles, HF decreases
            assert!(hf_weighted < hf_default, 1);
            
            // Ratio = hf_default / hf_weighted is approximately 2
            let ratio = hf_default * RAY / hf_weighted;
            assert!(ratio > (RAY * 199 / 100) && ratio < (RAY * 201 / 100), 2);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        // Set USDT (Asset 2) borrow weight to 110% (11000); the minimum is 100%
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            manage::set_borrow_weight(&storage_admin_cap, &mut storage, 2, 11000);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let hf_weighted_low = logic::user_health_factor(&_clock, &mut storage, &price_oracle, USER_1);
            
            // With 110% weight, HF is lower than default (100%), but higher than 200% weight
            assert!(hf_weighted_low < hf_default, 3);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    #[test]
    public fun test_borrow_weight_liquidation_trigger() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true, true);
        };

        // USER_1: Deposit 100 USDC, Borrow 50 USDT. Safe (assuming LT > 50%)
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER_1, 1, 100_000_000, &_clock);
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, USER_1, 2, 50_000_000, &_clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            assert!(logic::is_health(&_clock, &price_oracle, &mut storage, USER_1), 0);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        // Set USDT (Asset 2) borrow weight to 200% (20000)
        // Effective debt = 50 * 2.0 = 100. If 100 > 100 * LT (e.g., 0.85), user becomes liquidatable.
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            manage::set_borrow_weight(&storage_admin_cap, &mut storage, 2, 20000);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            // User is now unhealthy
            assert!(!logic::is_health(&_clock, &price_oracle, &mut storage, USER_1), 1);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // ==================== 3. Dynamic Calculator Tests ====================

    #[test]
    public fun test_borrow_weight_impact_on_dynamic_health_factor() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true, true);
        };

        // USER_1: Deposit 100 USDC, Borrow 40 USDT
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER_1, 1, 100_000_000, &_clock);
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, USER_1, 2, 40_000_000, &_clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let pool_usdt = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);

            // Case A: Default weight (100%), no extra borrow
            let hf_current_default = dynamic_calculator::dynamic_health_factor<USDT_TEST>(
                &_clock, &mut storage, &price_oracle, &mut pool_usdt, USER_1, 2, 0, 0, true
            );

            // Case B: Set weight to 200%
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            manage::set_borrow_weight(&storage_admin_cap, &mut storage, 2, 20000);
            
            // Case C: 200% weight, no extra borrow
            // HF decreases because existing 40U loan is weighted at 2.0
            let hf_current_weighted = dynamic_calculator::dynamic_health_factor<USDT_TEST>(
                &_clock, &mut storage, &price_oracle, &mut pool_usdt, USER_1, 2, 0, 0, true
            );
            assert!(hf_current_weighted < hf_current_default, 0);

            // Case D: 200% weight, pre-check borrowing another 10 USDT
            let hf_action_weighted = dynamic_calculator::dynamic_health_factor<USDT_TEST>(
                &_clock, &mut storage, &price_oracle, &mut pool_usdt, USER_1, 2, 0, 10_000_000, true
            );

            // HF decreases further due to new 10U loan (also weighted at 2.0)
            assert!(hf_action_weighted < hf_current_weighted, 1);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(pool_usdt);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // ==================== 4. Boundary Tests ====================

    #[test]
    public fun test_borrow_weight_boundary_values() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // Min weight: 100% (10000)
            manage::set_borrow_weight(&storage_admin_cap, &mut storage, 1, 10000);
            assert!(storage::get_borrow_weight(&storage, 1) == 10000, 0);

            // Max weight: 1000% (100000)
            manage::set_borrow_weight(&storage_admin_cap, &mut storage, 1, 100000);
            assert!(storage::get_borrow_weight(&storage, 1) == 100000, 1);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    #[test]
    #[expected_failure(abort_code = 1507)] // error::invalid_value()
    public fun test_borrow_weight_too_low() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            // 99% is too low (min is 100% / 10000)
            manage::set_borrow_weight(&storage_admin_cap, &mut storage, 1, 9900);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };
        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    #[test]
    #[expected_failure(abort_code = 1507)] // error::invalid_value()
    public fun test_borrow_weight_too_high() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            // 1001% is too high
            manage::set_borrow_weight(&storage_admin_cap, &mut storage, 1, 100100);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };
        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // ==================== 5. Weighted User Health Loan Value Tests ====================

    #[test]
    public fun test_weighted_user_health_loan_value_multiple_assets() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true, true);
        };

        // USER_1 borrows:
        // 1. 50 USDC (Asset 1)
        // 2. 50 USDT (Asset 2)
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER_1, 1, 300_000_000, &_clock); // Enough collateral
        incentive_v3_util::user_borrow<USDC_TEST>(&mut scenario, USER_1, 1, 50_000_000, &_clock);
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, USER_1, 2, 50_000_000, &_clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);

            // Set Weights:
            // USDC: 120% (12000)
            // USDT: 150% (15000)
            manage::set_borrow_weight(&storage_admin_cap, &mut storage, 1, 12000);
            manage::set_borrow_weight(&storage_admin_cap, &mut storage, 2, 15000);

            let weighted_value = logic::weighted_user_health_loan_value(&_clock, &price_oracle, &mut storage, USER_1);

            // Calculation (Assuming 1 USDC = 1 USDT = 1 USD for simplicity in test setup):
            // USDC: 50 * 1.2 = 60
            // USDT: 50 * 1.5 = 75
            // Total: 135 USD (scaled by decimals)
            
            // Note: user_loan_value returns value in USD with 8 decimals (standard in this protocol)
            // 135 * 10^8 = 135_0000_0000
            
            // Verify weighted value is higher than raw loan value
            let raw_value = logic::user_health_loan_value(&_clock, &price_oracle, &mut storage, USER_1);
            // Assert based on relationship rather than hardcoded constant
            assert!(raw_value > 0, 0);
            
            // Expected weighted value: raw_value * (WeightedSum / RawSum)
            // Here each asset is 50% of raw debt.
            // Expected = (raw_value * 0.5 * 1.2) + (raw_value * 0.5 * 1.5) = raw_value * 1.35
            assert!(weighted_value == (raw_value * 135 / 100), 1);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    #[test]
    public fun test_weighted_user_health_loan_value_no_loans() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };

        test_scenario::next_tx(&mut scenario, USER_1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            
            let weighted_value = logic::weighted_user_health_loan_value(&_clock, &price_oracle, &mut storage, USER_1);
            assert!(weighted_value == 0, 0);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }
}
