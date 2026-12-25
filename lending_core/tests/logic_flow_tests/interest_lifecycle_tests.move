// Verifies interest accrual economics over time with exact numbers:
// the compounded borrow index / linear supply index actually written to
// storage, the borrower's real repayment cost, the supplier's real
// withdrawal proceeds, and the treasury cut.
//
// Scenario: supplier puts in 10000 USDT, borrower takes 8000 USDT
// (utilization exactly 80% -> borrow rate 4%, supply rate 4% * 0.8 * 0.93
// = 2.976%), then exactly one year passes.
//
// Expected values (computed off-chain with the contract's exact integer
// ray math, rate_per_second = 4e25 / 31536000):
//   borrow_index  = 1.040810454360354976032448    (compounded, 3-term taylor)
//   supply_index  = 1.029760000000000000000000    (linear)
//   borrower debt = 8326.483634883 USDT  (interest 326.483634883)
//   supplier out  = 10297.6 USDT         (interest 297.6)
//   treasury      = 22.193379469 scaled  (22.853854442 in value)
#[test_only]
module lending_core::interest_lifecycle_tests {
    use std::vector;
    use sui::clock::{Self, Clock};
    use sui::coin::{Self, Coin};
    use sui::test_scenario::{Self, Scenario};

    use oracle::oracle::{Self, PriceOracle, OracleFeederCap};
    use lending_core::global;
    use lending_core::logic;
    use lending_core::lending;
    use lending_core::pool::{Pool};
    use lending_core::storage::{Self, Storage};
    use lending_core::usdt_test::{USDT_TEST};
    use lending_core::usdc_test::{USDC_TEST};
    use lending_core::base_lending_tests::{Self};

    const OWNER: address = @0xA;
    const SUPPLIER: address = @0xA1;
    const BORROWER: address = @0xB2;

    const USDT_ASSET: u8 = 0;
    const USDC_ASSET: u8 = 3;
    const USDT_ORACLE_ID: u8 = 0;

    const ONE_YEAR_MS: u64 = 31536000000;

    const EXPECTED_BORROW_INDEX: u256 = 1040810454360354976032448000;
    const EXPECTED_SUPPLY_INDEX: u256 = 1029760000000000000000000000;
    const EXPECTED_DEBT: u256 = 8326_483634883;
    const EXPECTED_TREASURY_SCALED: u256 = 22_193379469;

    #[test_only]
    fun deposit<T>(scenario: &mut Scenario, clock: &Clock, user: address, asset: u8, amount: u64) {
        test_scenario::next_tx(scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<T>>(scenario);
            let deposit_coin = coin::mint_for_testing<T>(amount, test_scenario::ctx(scenario));
            base_lending_tests::base_deposit_for_testing(scenario, clock, &mut pool, deposit_coin, asset, amount);
            test_scenario::return_shared(pool);
        };
    }

    // supplier 10000 USDT + borrower (20000 USDC collateral) borrows 8000 USDT,
    // all at t=0, then the clock advances one year and the USDT price is
    // refreshed (oracle prices go stale after 30s)
    #[test_only]
    fun setup_one_year(scenario: &mut Scenario): Clock {
        let clock = clock::create_for_testing(test_scenario::ctx(scenario));
        global::init_protocol(scenario);

        deposit<USDT_TEST>(scenario, &clock, SUPPLIER, USDT_ASSET, 10000_000000);
        deposit<USDC_TEST>(scenario, &clock, BORROWER, USDC_ASSET, 20000_000000);

        test_scenario::next_tx(scenario, BORROWER);
        {
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(scenario);
            base_lending_tests::base_borrow_for_testing(scenario, &clock, &mut pool, USDT_ASSET, 8000_000000);
            test_scenario::return_shared(pool);
        };

        clock::increment_for_testing(&mut clock, ONE_YEAR_MS);

        test_scenario::next_tx(scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
            let feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(scenario);
            oracle::update_token_price_for_testing(&feeder_cap, &clock, &mut price_oracle, USDT_ORACLE_ID, 1_000000000);
            test_scenario::return_to_sender(scenario, feeder_cap);
            test_scenario::return_shared(price_oracle);
        };

        clock
    }

    #[test]
    public fun test_one_year_accrual_full_lifecycle() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup_one_year(&mut scenario);

        // Borrower repays with 8400 USDT: the debt costs exactly
        // 8000 * borrow_index and the rest comes back
        test_scenario::next_tx(&mut scenario, BORROWER);
        {
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let repay_coin = coin::mint_for_testing<USDT_TEST>(8400_000000, test_scenario::ctx(&mut scenario));
            base_lending_tests::base_repay_for_testing(&mut scenario, &clock, &mut pool, repay_coin, USDT_ASSET, 8400_000000);
            test_scenario::return_shared(pool);
        };

        test_scenario::next_tx(&mut scenario, BORROWER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // Indexes written to storage match the off-chain computation
            let (supply_index, borrow_index) = storage::get_index(&mut storage, USDT_ASSET);
            assert!(borrow_index == EXPECTED_BORROW_INDEX, 0);
            assert!(supply_index == EXPECTED_SUPPLY_INDEX, 1);

            // Debt fully cleared
            let (_, debt) = storage::get_user_balance(&mut storage, USDT_ASSET, BORROWER);
            assert!(debt == 0, 2);
            let (_, loans) = storage::get_user_assets(&storage, BORROWER);
            assert!(vector::length(&loans) == 0, 3);

            // Refund: 8400 - 8326.483634883 = 73.516365117, truncated to
            // 6-decimal token units
            let refund = test_scenario::take_from_sender<Coin<USDT_TEST>>(&scenario);
            assert!(coin::value(&refund) == 73_516365, 4);

            // Treasury took its scaled cut (reserve factor 7% of the borrow
            // interest, discounted by the supply index)
            assert!(storage::get_treasury_balance(&storage, USDT_ASSET) == EXPECTED_TREASURY_SCALED, 5);

            test_scenario::return_to_sender(&scenario, refund);
            test_scenario::return_shared(storage);
        };

        // Supplier withdraws everything: 10000 * 1.02976 = 10297.6 USDT
        test_scenario::next_tx(&mut scenario, SUPPLIER);
        {
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            base_lending_tests::base_withdraw_for_testing(&mut scenario, &clock, &mut pool, USDT_ASSET, 10297_600000);
            test_scenario::return_shared(pool);
        };

        test_scenario::next_tx(&mut scenario, SUPPLIER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);

            let withdrawn = test_scenario::take_from_sender<Coin<USDT_TEST>>(&scenario);
            assert!(coin::value(&withdrawn) == 10297_600000, 0);

            // The position is closed out completely
            let (supply, _) = storage::get_user_balance(&mut storage, USDT_ASSET, SUPPLIER);
            assert!(supply == 0, 1);
            let (collaterals, _) = storage::get_user_assets(&storage, SUPPLIER);
            assert!(vector::length(&collaterals) == 0, 2);

            // Borrower interest in normalized units
            assert!(EXPECTED_DEBT - 8000_000000000 == 326483634883, 3);

            test_scenario::return_to_sender(&scenario, withdrawn);
            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // The interest rates stored after each action match the rate model:
    // at 80% utilization (jump branch boundary) and at 40% after repay
    #[test]
    public fun test_interest_rates_track_utilization() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        global::init_protocol(&mut scenario);

        deposit<USDT_TEST>(&mut scenario, &clock, SUPPLIER, USDT_ASSET, 10000_000000);
        deposit<USDC_TEST>(&mut scenario, &clock, BORROWER, USDC_ASSET, 20000_000000);

        test_scenario::next_tx(&mut scenario, BORROWER);
        {
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            base_lending_tests::base_borrow_for_testing(&mut scenario, &clock, &mut pool, USDT_ASSET, 8000_000000);
            test_scenario::return_shared(pool);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            // utilization 80%: borrow = 0.8 * 5% = 4%, supply = 4% * 0.8 * 0.93
            let (supply_rate, borrow_rate) = storage::get_current_rate(&mut storage, USDT_ASSET);
            assert!(borrow_rate == 40000000000000000000000000, 0);
            assert!(supply_rate == 29760000000000000000000000, 1);
            test_scenario::return_shared(storage);
        };

        // Repay half the debt at the same timestamp: utilization drops to 40%
        test_scenario::next_tx(&mut scenario, BORROWER);
        {
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let repay_coin = coin::mint_for_testing<USDT_TEST>(4000_000000, test_scenario::ctx(&mut scenario));
            base_lending_tests::base_repay_for_testing(&mut scenario, &clock, &mut pool, repay_coin, USDT_ASSET, 4000_000000);
            test_scenario::return_shared(pool);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            // utilization 40%: borrow = 0.4 * 5% = 2%, supply = 2% * 0.4 * 0.93
            let (supply_rate, borrow_rate) = storage::get_current_rate(&mut storage, USDT_ASSET);
            assert!(borrow_rate == 20000000000000000000000000, 2);
            assert!(supply_rate == 7440000000000000000000000, 3);
            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Someone who deposits after a year of accrual is priced in at the
    // current index: an immediate full withdrawal returns exactly the
    // deposit, no share of past interest
    #[test]
    public fun test_late_depositor_gets_no_windfall() {
        let late_user = @0xC2;
        let scenario = test_scenario::begin(OWNER);
        let clock = setup_one_year(&mut scenario);

        deposit<USDT_TEST>(&mut scenario, &clock, late_user, USDT_ASSET, 1000_000000);

        test_scenario::next_tx(&mut scenario, late_user);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // scaled position = 1000e9 / 1.02976 (rounded half-up)
            let (scaled_supply, _) = storage::get_user_balance(&mut storage, USDT_ASSET, late_user);
            assert!(scaled_supply == 971_100062150, 0);
            // which is worth exactly the deposited amount today
            assert!(logic::user_collateral_balance(&mut storage, USDT_ASSET, late_user) == 1000_000000000, 1);

            test_scenario::return_shared(storage);
        };

        test_scenario::next_tx(&mut scenario, late_user);
        {
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            base_lending_tests::base_withdraw_for_testing(&mut scenario, &clock, &mut pool, USDT_ASSET, 1000_000000);
            test_scenario::return_shared(pool);
        };

        test_scenario::next_tx(&mut scenario, late_user);
        {
            let withdrawn = test_scenario::take_from_sender<Coin<USDT_TEST>>(&scenario);
            assert!(coin::value(&withdrawn) == 1000_000000, 2);
            test_scenario::return_to_sender(&scenario, withdrawn);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Two suppliers with a 1:3 split earn interest in exactly that ratio
    #[test]
    public fun test_interest_is_split_proportionally() {
        let supplier_small = @0xD1;
        let supplier_big = @0xD2;
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        global::init_protocol(&mut scenario);

        deposit<USDT_TEST>(&mut scenario, &clock, supplier_small, USDT_ASSET, 2500_000000);
        deposit<USDT_TEST>(&mut scenario, &clock, supplier_big, USDT_ASSET, 7500_000000);
        deposit<USDC_TEST>(&mut scenario, &clock, BORROWER, USDC_ASSET, 20000_000000);

        test_scenario::next_tx(&mut scenario, BORROWER);
        {
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            base_lending_tests::base_borrow_for_testing(&mut scenario, &clock, &mut pool, USDT_ASSET, 8000_000000);
            test_scenario::return_shared(pool);
        };

        clock::increment_for_testing(&mut clock, ONE_YEAR_MS);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::update_state_of_all(&clock, &mut storage);

            // Both positions grew by the same supply index: 2.976% each
            let small = logic::user_collateral_balance(&mut storage, USDT_ASSET, supplier_small);
            let big = logic::user_collateral_balance(&mut storage, USDT_ASSET, supplier_big);
            assert!(small == 2574_400000000, 0);
            assert!(big == 7723_200000000, 1);
            assert!(big == 3 * small, 2);

            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }
}
