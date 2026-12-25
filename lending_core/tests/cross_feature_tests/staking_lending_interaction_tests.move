// Verifies that the SUI liquid-staking pool manager is invisible to the
// lending accounting: staking moves pool cash into vSUI but must never
// change storage balances, indexes, or rates, and every lending flow
// (withdraw, borrow, full interest lifecycle) must produce the exact same
// numbers whether or not the pool's cash is staked.
//
// Setup from base_sui::initial_protocol(_, _, true):
//   SUI  asset 0, oracle 0, price $0.50, ltv 55%, optimal 55%,
//        multiplier 11.636%, reserve_factor 20%
//   USDC asset 1, oracle 1, price $0.9999, ltv 60%
//   pool manager target: keep 50 SUI cash, stake the rest
#[test_only]
module lending_core::staking_lending_interaction_tests {
    use std::vector;
    use sui::balance;
    use sui::clock::{Self, Clock};
    use sui::coin::{Self, Coin};
    use sui::sui::{SUI};
    use sui::test_scenario::{Self, Scenario};

    use oracle::oracle::{Self, PriceOracle, OracleFeederCap};
    use sui_system::sui_system::{SuiSystemState};
    use lending_core::base_sui;
    use lending_core::pool::{Self, Pool};
    use lending_core::storage::{Self, Storage};
    use lending_core::usdc_test::{USDC_TEST};
    use lending_core::incentive_v2::{Incentive as IncentiveV2};
    use lending_core::incentive_v3::{Self, Incentive as IncentiveV3};
    use lending_core::pool_manager_lending_test::{Self};

    const OWNER: address = @0xA;
    const SUPPLIER: address = @0xA1;
    const BORROWER: address = @0xB2;

    const RAY: u256 = 1_000000000_000000000_000000000;

    const SUI_ASSET: u8 = 0;
    const USDC_ASSET: u8 = 1;
    const SUI_ORACLE_ID: u8 = 0;
    const USDC_ORACLE_ID: u8 = 1;

    const ONE_YEAR_MS: u64 = 31536000000;

    // 100 SUI supplied / 40 borrowed -> utilization 40%:
    // borrow rate = 0.4 * 11.636% = 4.6544%
    // supply rate = 4.6544% * 0.4 * 0.8 = 1.489408%
    const EXPECTED_BORROW_RATE: u256 = 46544000000000000000000000;
    const EXPECTED_SUPPLY_RATE: u256 = 14894080000000000000000000;
    const EXPECTED_BORROW_INDEX: u256 = 1047642853512232786433464000;
    const EXPECTED_SUPPLY_INDEX: u256 = 1014894080000000000000000000;
    const EXPECTED_DEBT: u256 = 41_905714140;
    const EXPECTED_TREASURY_SCALED: u256 = 375549366;
    const EXPECTED_SUPPLIER_BALANCE: u256 = 101_489408000;

    #[test_only]
    fun deposit<T>(scenario: &mut Scenario, clock: &Clock, user: address, asset: u8, amount: u64) {
        test_scenario::next_tx(scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<T>>(scenario);
            let storage = test_scenario::take_shared<Storage>(scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(scenario);

            let deposit_coin = coin::mint_for_testing<T>(amount, test_scenario::ctx(scenario));
            incentive_v3::entry_deposit<T>(clock, &mut storage, &mut pool, asset, deposit_coin, amount, &mut incentive_v2, &mut incentive_v3, test_scenario::ctx(scenario));

            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
        };
    }

    // Borrow via the v2 path (staked pools require it); asserts the exact
    // amount received
    #[test_only]
    fun borrow_sui_v2(scenario: &mut Scenario, clock: &Clock, user: address, amount: u64) {
        test_scenario::next_tx(scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(scenario);
            let storage = test_scenario::take_shared<Storage>(scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(scenario);

            let borrowed = incentive_v3::borrow_v2<SUI>(clock, &price_oracle, &mut storage, &mut pool, SUI_ASSET, amount, &mut incentive_v2, &mut incentive_v3, &mut system_state, test_scenario::ctx(scenario));
            assert!(balance::value(&borrowed) == amount, 100);
            sui::transfer::public_transfer(coin::from_balance(borrowed, test_scenario::ctx(scenario)), user);

            test_scenario::return_shared(system_state);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
        };
    }

    #[test_only]
    fun refresh_stake(scenario: &mut Scenario) {
        test_scenario::next_tx(scenario, OWNER);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(scenario);
            pool::refresh_stake(&mut pool, &mut system_state, test_scenario::ctx(scenario));
            test_scenario::return_shared(system_state);
            test_scenario::return_shared(pool);
        };
    }

    #[test_only]
    fun update_prices(scenario: &mut Scenario, clock: &Clock) {
        test_scenario::next_tx(scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
            let feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(scenario);
            oracle::update_token_price_for_testing(&feeder_cap, clock, &mut price_oracle, SUI_ORACLE_ID, 500000000);
            oracle::update_token_price_for_testing(&feeder_cap, clock, &mut price_oracle, USDC_ORACLE_ID, 999900);
            test_scenario::return_to_sender(scenario, feeder_cap);
            test_scenario::return_shared(price_oracle);
        };
    }

    // SUPPLIER 100 SUI, BORROWER 200 USDC collateral + 40 SUI debt, all at t=0
    #[test_only]
    fun setup_with_position(scenario: &mut Scenario, clock: &Clock) {
        base_sui::initial_protocol(scenario, clock, true);
        pool_manager_lending_test::initial_incentive_v2_v3(scenario);

        deposit<SUI>(scenario, clock, SUPPLIER, SUI_ASSET, 100_000000000);
        deposit<USDC_TEST>(scenario, clock, BORROWER, USDC_ASSET, 200_000000);
        borrow_sui_v2(scenario, clock, BORROWER, 40_000000000);
    }

    // Staking rebalances pool cash but must not move a single unit of
    // lending state
    #[test]
    public fun test_staking_does_not_change_lending_accounting() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        setup_with_position(&mut scenario, &clock);

        // Snapshot before staking: pool cash is 100 - 40 = 60 SUI
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            let (cash, _, _) = pool::get_pool_info(&pool);
            assert!(cash == 60_000000000, 0);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
        };

        refresh_stake(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // Pool cash rebalanced to the 50 SUI target (10 SUI staked)...
            let (cash, _, _) = pool::get_pool_info(&pool);
            assert!(cash == 50_000000000, 1);

            // ...while every piece of lending state is bit-identical
            let (total_supply, total_borrow) = storage::get_total_supply(&mut storage, SUI_ASSET);
            assert!(total_supply == 100_000000000, 2);
            assert!(total_borrow == 40_000000000, 3);
            let (supplier_balance, _) = storage::get_user_balance(&mut storage, SUI_ASSET, SUPPLIER);
            assert!(supplier_balance == 100_000000000, 4);
            let (_, borrower_debt) = storage::get_user_balance(&mut storage, SUI_ASSET, BORROWER);
            assert!(borrower_debt == 40_000000000, 5);
            let (supply_index, borrow_index) = storage::get_index(&mut storage, SUI_ASSET);
            assert!(supply_index == RAY && borrow_index == RAY, 6);
            let (supply_rate, borrow_rate) = storage::get_current_rate(&mut storage, SUI_ASSET);
            assert!(borrow_rate == EXPECTED_BORROW_RATE, 7);
            assert!(supply_rate == EXPECTED_SUPPLY_RATE, 8);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(clock);
    }

    // A withdrawal larger than the pool's unstaked cash must transparently
    // unstake and pay out the exact requested amount
    #[test]
    public fun test_withdraw_beyond_pool_cash_unstakes() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        setup_with_position(&mut scenario, &clock);
        refresh_stake(&mut scenario); // cash 50, staked 10

        // 60 SUI is the maximum the supplier can withdraw while 40 is lent
        // out, and it exceeds the 50 SUI cash on hand
        test_scenario::next_tx(&mut scenario, SUPPLIER);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            let withdrawn = incentive_v3::withdraw_v2<SUI>(&clock, &price_oracle, &mut storage, &mut pool, SUI_ASSET, 60_000000000, &mut incentive_v2, &mut incentive_v3, &mut system_state, test_scenario::ctx(&mut scenario));
            assert!(balance::value(&withdrawn) == 60_000000000, 0);
            sui::transfer::public_transfer(coin::from_balance(withdrawn, test_scenario::ctx(&mut scenario)), SUPPLIER);

            let (supplier_balance, _) = storage::get_user_balance(&mut storage, SUI_ASSET, SUPPLIER);
            assert!(supplier_balance == 40_000000000, 1);

            test_scenario::return_shared(system_state);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(clock);
    }

    // A borrow larger than the pool's unstaked cash must also unstake
    // transparently and deliver the exact amount
    #[test]
    public fun test_borrow_beyond_pool_cash_unstakes() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base_sui::initial_protocol(&mut scenario, &clock, true);
        pool_manager_lending_test::initial_incentive_v2_v3(&mut scenario);

        deposit<SUI>(&mut scenario, &clock, SUPPLIER, SUI_ASSET, 100_000000000);
        refresh_stake(&mut scenario); // cash 50, staked 50
        deposit<USDC_TEST>(&mut scenario, &clock, BORROWER, USDC_ASSET, 200_000000);

        // 80 SUI > 50 SUI cash: the exact-amount assert inside the helper
        // proves the unstake path delivered in full
        borrow_sui_v2(&mut scenario, &clock, BORROWER, 80_000000000);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (_, borrower_debt) = storage::get_user_balance(&mut storage, SUI_ASSET, BORROWER);
            assert!(borrower_debt == 80_000000000, 0);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(clock);
    }

    // One year of interest on a staked pool must produce exactly the same
    // numbers as the pure rate model: staking cannot leak into the math
    #[test]
    public fun test_staked_pool_interest_lifecycle() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        setup_with_position(&mut scenario, &clock);
        refresh_stake(&mut scenario); // cash 50, staked 10

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (supply_rate, borrow_rate) = storage::get_current_rate(&mut storage, SUI_ASSET);
            assert!(borrow_rate == EXPECTED_BORROW_RATE, 0);
            assert!(supply_rate == EXPECTED_SUPPLY_RATE, 1);
            test_scenario::return_shared(storage);
        };

        clock::increment_for_testing(&mut clock, ONE_YEAR_MS);
        update_prices(&mut scenario, &clock);

        // Borrower repays with 45 SUI: debt = 40 * borrow_index
        test_scenario::next_tx(&mut scenario, BORROWER);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            let repay_coin = coin::mint_for_testing<SUI>(45_000000000, test_scenario::ctx(&mut scenario));
            incentive_v3::entry_repay<SUI>(&clock, &price_oracle, &mut storage, &mut pool, SUI_ASSET, repay_coin, 45_000000000, &mut incentive_v2, &mut incentive_v3, test_scenario::ctx(&mut scenario));

            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
        };

        test_scenario::next_tx(&mut scenario, BORROWER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // 45 - 41.905714140 comes back
            let refund = test_scenario::take_from_sender<Coin<SUI>>(&scenario);
            assert!(coin::value(&refund) == 3_094285860, 0);

            let (supply_index, borrow_index) = storage::get_index(&mut storage, SUI_ASSET);
            assert!(borrow_index == EXPECTED_BORROW_INDEX, 1);
            assert!(supply_index == EXPECTED_SUPPLY_INDEX, 2);
            assert!(EXPECTED_DEBT == 41_905714140, 3);

            let (_, borrower_debt) = storage::get_user_balance(&mut storage, SUI_ASSET, BORROWER);
            assert!(borrower_debt == 0, 4);
            let (_, loans) = storage::get_user_assets(&storage, BORROWER);
            assert!(vector::length(&loans) == 0, 5);

            assert!(storage::get_treasury_balance(&storage, SUI_ASSET) == EXPECTED_TREASURY_SCALED, 6);

            test_scenario::return_to_sender(&scenario, refund);
            test_scenario::return_shared(storage);
        };

        // Supplier exits with 100 * 1.01489408 = 101.489408 SUI; the pool
        // must unstake to cover it (cash is 50 + 41.9 = 91.9)
        test_scenario::next_tx(&mut scenario, SUPPLIER);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            assert!(EXPECTED_SUPPLIER_BALANCE == 101_489408000, 0);
            let withdrawn = incentive_v3::withdraw_v2<SUI>(&clock, &price_oracle, &mut storage, &mut pool, SUI_ASSET, 101_489408000, &mut incentive_v2, &mut incentive_v3, &mut system_state, test_scenario::ctx(&mut scenario));
            assert!(balance::value(&withdrawn) == 101_489408000, 1);
            sui::transfer::public_transfer(coin::from_balance(withdrawn, test_scenario::ctx(&mut scenario)), SUPPLIER);

            let (supplier_balance, _) = storage::get_user_balance(&mut storage, SUI_ASSET, SUPPLIER);
            assert!(supplier_balance == 0, 2);
            let (collaterals, _) = storage::get_user_assets(&storage, SUPPLIER);
            assert!(vector::length(&collaterals) == 0, 3);

            test_scenario::return_shared(system_state);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(clock);
    }
}
