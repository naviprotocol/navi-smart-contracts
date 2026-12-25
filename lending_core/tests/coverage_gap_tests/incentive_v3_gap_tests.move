#[test_only]
module lending_core::incentive_v3_gap_tests {
    use std::vector;
    use sui::clock::{Self, Clock};
    use sui::coin::{Self, Coin};
    use sui::test_scenario::{Self, Scenario};
    use sui_system::sui_system::{SuiSystemState};
    use sui_system::governance_test_utils::{
        create_validator_for_testing,
        create_sui_system_state_for_testing,
        advance_epoch
    };

    use oracle::oracle::{Self, PriceOracle, OracleFeederCap};
    use lending_core::constants;
    use lending_core::base;
    use lending_core::base_lending_tests;
    use lending_core::manage::{Self, BorrowFeeCap};
    use lending_core::incentive_v2::{Self, Incentive as IncentiveV2, OwnerCap as IncentiveOwnerCap};
    use lending_core::incentive_v3::{Self, Incentive as IncentiveV3};
    use lending_core::pool::{Pool};
    use lending_core::storage::{Self, Storage, StorageAdminCap, OwnerCap as StorageOwnerCap};
    use lending_core::sui_test::{SUI_TEST};
    use lending_core::usdc_test::{USDC_TEST};
    use lending_core::usdt_test::{USDT_TEST};
    use lending_core::eth_test::{ETH_TEST};

    const OWNER: address = @0xA;
    const USER: address = @0xB;
    const OTHER_USER: address = @0xC;
    const VALIDATOR: address = @0x1;

    // base::initial_protocol: reserves SUI_TEST(0, $0.5), USDC_TEST(1, $1), USDT_TEST(2), ETH_TEST(3, $2048, ltv 75%, lt 80%)
    const SUI_ASSET: u8 = 0;
    const USDC_ASSET: u8 = 1;
    const USDT_ASSET: u8 = 2;
    const ETH_ASSET: u8 = 3;
    const ETH_ORACLE_ID: u8 = 3;

    #[test_only]
    fun setup(scenario: &mut Scenario, clock: &Clock) {
        base::initial_protocol(scenario, clock);

        test_scenario::next_tx(scenario, OWNER);
        {
            let storage_owner_cap = test_scenario::take_from_sender<StorageOwnerCap>(scenario);
            incentive_v2::create_and_transfer_owner(&storage_owner_cap, test_scenario::ctx(scenario));
            test_scenario::return_to_sender(scenario, storage_owner_cap);
        };

        test_scenario::next_tx(scenario, OWNER);
        {
            let owner_cap = test_scenario::take_from_sender<IncentiveOwnerCap>(scenario);
            let storage = test_scenario::take_shared<Storage>(scenario);
            incentive_v2::create_incentive(&owner_cap, test_scenario::ctx(scenario));
            manage::create_incentive_v3_with_storage(&owner_cap, &storage, test_scenario::ctx(scenario));
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(scenario, owner_cap);
        };
    }

    #[test_only]
    fun setup_sui_system_state(scenario: &mut Scenario) {
        test_scenario::next_tx(scenario, @0x0);
        {
            let ctx = test_scenario::ctx(scenario);
            let validators = vector[create_validator_for_testing(VALIDATOR, 100, ctx)];
            create_sui_system_state_for_testing(validators, 0, 0, ctx);
        };
        advance_epoch(scenario);
    }

    #[test_only]
    fun deposit<T>(scenario: &mut Scenario, clock: &Clock, user: address, asset: u8, amount: u64) {
        test_scenario::next_tx(scenario, user);
        let pool = test_scenario::take_shared<Pool<T>>(scenario);
        let deposit_coin = coin::mint_for_testing<T>(amount, test_scenario::ctx(scenario));
        base_lending_tests::base_deposit_for_testing<T>(scenario, clock, &mut pool, deposit_coin, asset, amount);
        test_scenario::return_shared(pool);
    }

    #[test_only]
    fun borrow<T>(scenario: &mut Scenario, clock: &Clock, user: address, asset: u8, amount: u64) {
        test_scenario::next_tx(scenario, user);
        let pool = test_scenario::take_shared<Pool<T>>(scenario);
        base_lending_tests::base_borrow_for_testing<T>(scenario, clock, &mut pool, asset, amount);
        test_scenario::return_shared(pool);
    }

    #[test_only]
    fun set_price(scenario: &mut Scenario, clock: &Clock, oracle_id: u8, price: u256) {
        test_scenario::next_tx(scenario, OWNER);
        let oracle_feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(scenario);
        let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
        oracle::update_token_price_for_testing(&oracle_feeder_cap, clock, &mut price_oracle, oracle_id, price);
        test_scenario::return_shared(price_oracle);
        test_scenario::return_to_sender(scenario, oracle_feeder_cap);
    }

    // ---------- incentive_v3::entry_repay_on_behalf_of_user ----------

    // repaying more than the debt returns the excess to the sender as a coin
    #[test]
    public fun test_entry_repay_on_behalf_of_user_excess_returned_to_sender() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        setup(&mut scenario, &clock);

        deposit<USDC_TEST>(&mut scenario, &clock, OWNER, USDC_ASSET, 10000_000000);
        deposit<SUI_TEST>(&mut scenario, &clock, USER, SUI_ASSET, 1000_000000000);
        borrow<USDC_TEST>(&mut scenario, &clock, USER, USDC_ASSET, 100_000000);

        test_scenario::next_tx(&mut scenario, OTHER_USER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let repay_coin = coin::mint_for_testing<USDC_TEST>(250_000000, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_repay_on_behalf_of_user<USDC_TEST>(
                &clock,
                &price_oracle,
                &mut stg,
                &mut usdc_pool,
                USDC_ASSET,
                repay_coin,
                250_000000,
                USER,
                &mut incentive_v2,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            let (_, usdc_borrowed) = storage::get_user_balance(&mut stg, USDC_ASSET, USER);
            assert!(usdc_borrowed == 0, 0);

            test_scenario::return_shared(usdc_pool);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(stg);
        };

        test_scenario::next_tx(&mut scenario, OTHER_USER);
        {
            let excess = test_scenario::take_from_sender<Coin<USDC_TEST>>(&scenario);
            assert!(coin::value(&excess) == 150_000000, 1);
            test_scenario::return_to_sender(&scenario, excess);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // ---------- incentive_v3::socialize_bad_debt ----------

    // CoinType (USDC_TEST) is not the coin type of asset 0 (SUI_TEST) -> invalid_coin_type
    #[test]
    #[expected_failure(abort_code = 1505, location = lending_core::incentive_v3)]
    public fun test_socialize_bad_debt_coin_type_mismatch_aborts_invalid_coin_type() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        setup(&mut scenario, &clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_owner_cap = test_scenario::take_from_sender<StorageOwnerCap>(&scenario);
            let stg = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            incentive_v3::socialize_bad_debt<USDC_TEST>(&storage_owner_cap, &clock, &price_oracle, &mut stg, &mut incentive_v3, SUI_ASSET, USER, 1);

            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(stg);
            test_scenario::return_to_sender(&scenario, storage_owner_cap);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // ---------- incentive_v3::remove_user_borrow_fee_rate ----------

    // the user has a per-asset table but no entry for the removed asset: nothing is removed and the
    // other asset's override stays in place
    #[test]
    public fun test_remove_user_borrow_fee_rate_for_unset_asset_keeps_other_rates() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        setup(&mut scenario, &clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            manage::mint_borrow_fee_cap(&storage_admin_cap, OWNER, test_scenario::ctx(&mut scenario));
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let borrow_fee_cap = test_scenario::take_from_sender<BorrowFeeCap>(&scenario);

            manage::set_borrow_fee_rate(&borrow_fee_cap, &mut incentive_v3, 100, test_scenario::ctx(&mut scenario)); // 1%
            manage::set_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive_v3, USER, SUI_ASSET, 50, test_scenario::ctx(&mut scenario)); // 0.5%
            assert!(incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive_v3, USER, SUI_ASSET, 100_000_000) == 500_000, 0);
            assert!(incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive_v3, USER, USDC_ASSET, 100_000_000) == 1_000_000, 1);

            // USER has a table, but no entry for USDC: the inner "contains" check is false
            manage::remove_incentive_v3_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive_v3, USER, USDC_ASSET, test_scenario::ctx(&mut scenario));
            // OTHER_USER has no table at all: the outer "contains" check is false
            manage::remove_incentive_v3_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive_v3, OTHER_USER, SUI_ASSET, test_scenario::ctx(&mut scenario));

            assert!(incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive_v3, USER, SUI_ASSET, 100_000_000) == 500_000, 2);
            assert!(incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive_v3, USER, USDC_ASSET, 100_000_000) == 1_000_000, 3);
            assert!(incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive_v3, OTHER_USER, SUI_ASSET, 100_000_000) == 1_000_000, 4);

            test_scenario::return_to_sender(&scenario, borrow_fee_cap);
            test_scenario::return_shared(incentive_v3);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // ---------- incentive_v3::version_migrate (through manage) ----------

    #[test]
    public fun test_incentive_v3_version_migrate_from_previous_version_succeeds() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        setup(&mut scenario, &clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);

            incentive_v3::set_version_for_testing(&mut incentive_v3, constants::version() - 1);
            manage::incentive_v3_version_migrate(&storage_admin_cap, &mut incentive_v3);
            // passes only when the object version equals constants::version() after the migration
            incentive_v3::version_verification(&incentive_v3);

            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_shared(incentive_v3);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // repaying less than the debt leaves no excess: the zero balance is destroyed, no coin is sent
    #[test]
    public fun test_entry_repay_on_behalf_of_user_without_excess_destroys_zero() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        setup(&mut scenario, &clock);

        deposit<USDC_TEST>(&mut scenario, &clock, OWNER, USDC_ASSET, 10000_000000);
        deposit<SUI_TEST>(&mut scenario, &clock, USER, SUI_ASSET, 1000_000000000);
        borrow<USDC_TEST>(&mut scenario, &clock, USER, USDC_ASSET, 100_000000);

        test_scenario::next_tx(&mut scenario, OTHER_USER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let repay_coin = coin::mint_for_testing<USDC_TEST>(40_000000, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_repay_on_behalf_of_user<USDC_TEST>(
                &clock,
                &price_oracle,
                &mut stg,
                &mut usdc_pool,
                USDC_ASSET,
                repay_coin,
                40_000000,
                USER,
                &mut incentive_v2,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            let (_, usdc_borrowed) = storage::get_user_balance(&mut stg, USDC_ASSET, USER);
            assert!(usdc_borrowed == 60_000000000, 0);

            test_scenario::return_shared(usdc_pool);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(stg);
        };

        test_scenario::next_tx(&mut scenario, OTHER_USER);
        {
            assert!(!test_scenario::has_most_recent_for_sender<Coin<USDC_TEST>>(&scenario), 1);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // ---------- logic::execute_socialize_bad_debt ----------

    // the account has no loan in the asset -> user_have_no_loan (reached through incentive_v3::socialize_bad_debt)
    #[test]
    #[expected_failure(abort_code = 1602, location = lending_core::logic)]
    public fun test_socialize_bad_debt_user_without_loan_aborts_user_have_no_loan() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        setup(&mut scenario, &clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_owner_cap = test_scenario::take_from_sender<StorageOwnerCap>(&scenario);
            let stg = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let (_, loans) = storage::get_user_assets(&stg, USER);
            assert!(vector::length(&loans) == 0, 0);

            incentive_v3::socialize_bad_debt<USDT_TEST>(&storage_owner_cap, &clock, &price_oracle, &mut stg, &mut incentive_v3, USDT_ASSET, USER, 1);

            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(stg);
            test_scenario::return_to_sender(&scenario, storage_owner_cap);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // USER supplies 1 ETH ($2048) and borrows 1500 USDC; ETH then drops to $1600 so that
    // 1600 * 80% = 1280 < 1500 makes the position liquidatable.
    #[test_only]
    fun setup_underwater_eth_position(scenario: &mut Scenario, clock: &Clock) {
        deposit<USDC_TEST>(scenario, clock, OWNER, USDC_ASSET, 10000_000000);
        deposit<ETH_TEST>(scenario, clock, USER, ETH_ASSET, 1_000000000);
        borrow<USDC_TEST>(scenario, clock, USER, USDC_ASSET, 1500_000000);
        set_price(scenario, clock, ETH_ORACLE_ID, 1600_000000000);
    }

    #[test_only]
    fun assert_dust_liquidation_result(scenario: &mut Scenario) {
        test_scenario::next_tx(scenario, OWNER);
        let stg = test_scenario::take_shared<Storage>(scenario);
        // 1 unit of USDC (6 decimals) is 1000 in the 9-decimal scaled book; collateral out rounded to 0
        let (_, usdc_borrowed) = storage::get_user_balance(&mut stg, USDC_ASSET, USER);
        assert!(usdc_borrowed == 1500_000000000 - 1000, 100);
        let (eth_supplied, _) = storage::get_user_balance(&mut stg, ETH_ASSET, USER);
        assert!(eth_supplied == 1_000000000, 101);
        assert!(storage::get_treasury_balance(&stg, ETH_ASSET) == 0, 102);
        test_scenario::return_shared(stg);
        // nothing was paid out to the liquidator
        assert!(!test_scenario::has_most_recent_for_sender<Coin<ETH_TEST>>(scenario), 103);
    }

    // liquidating 1 unit of USDC against $1600 ETH yields 0 collateral, so the bonus balance is
    // zero and entry_liquidation takes the balance::destroy_zero branch
    #[test]
    public fun test_entry_liquidation_zero_collateral_out_destroys_zero_bonus() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        setup(&mut scenario, &clock);
        setup_underwater_eth_position(&mut scenario, &clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let eth_pool = test_scenario::take_shared<Pool<ETH_TEST>>(&scenario);
            let debt_coin = coin::mint_for_testing<USDC_TEST>(1, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_liquidation<USDC_TEST, ETH_TEST>(
                &clock,
                &price_oracle,
                &mut stg,
                USDC_ASSET,
                &mut usdc_pool,
                debt_coin,
                ETH_ASSET,
                &mut eth_pool,
                USER,
                1,
                &mut incentive_v2,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(eth_pool);
            test_scenario::return_shared(usdc_pool);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(stg);
        };

        assert_dust_liquidation_result(&mut scenario);

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_entry_liquidation_v2_zero_collateral_out_destroys_zero_bonus() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        setup(&mut scenario, &clock);
        setup_sui_system_state(&mut scenario);
        setup_underwater_eth_position(&mut scenario, &clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let eth_pool = test_scenario::take_shared<Pool<ETH_TEST>>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let debt_coin = coin::mint_for_testing<USDC_TEST>(1, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_liquidation_v2<USDC_TEST, ETH_TEST>(
                &clock,
                &price_oracle,
                &mut stg,
                USDC_ASSET,
                &mut usdc_pool,
                debt_coin,
                ETH_ASSET,
                &mut eth_pool,
                USER,
                1,
                &mut incentive_v2,
                &mut incentive_v3,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(system_state);
            test_scenario::return_shared(eth_pool);
            test_scenario::return_shared(usdc_pool);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(stg);
        };

        assert_dust_liquidation_result(&mut scenario);

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // a deposit on behalf of a user is credited to that user, not to the sender
    #[test]
    public fun test_entry_deposit_on_behalf_of_user_credits_the_user() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        setup(&mut scenario, &clock);

        test_scenario::next_tx(&mut scenario, OTHER_USER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let deposit_coin = coin::mint_for_testing<USDC_TEST>(100_000000, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_deposit_on_behalf_of_user<USDC_TEST>(
                &clock, &mut stg, &mut usdc_pool, USDC_ASSET, deposit_coin, 100_000000, USER,
                &mut incentive_v2, &mut incentive_v3, test_scenario::ctx(&mut scenario)
            );

            let (user_supply, _) = storage::get_user_balance(&mut stg, USDC_ASSET, USER);
            assert!(user_supply == 100_000000000, 0);
            let (sender_supply, _) = storage::get_user_balance(&mut stg, USDC_ASSET, OTHER_USER);
            assert!(sender_supply == 0, 1);

            test_scenario::return_shared(usdc_pool);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(stg);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // entry_withdraw_v2 rejects a withdrawal of less than one coin unit
    #[test]
    #[expected_failure(abort_code = 1601, location = lending_core::lending)]
    public fun test_entry_withdraw_v2_below_one_coin_unit_rejected() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        setup(&mut scenario, &clock);
        setup_sui_system_state(&mut scenario);

        deposit<USDC_TEST>(&mut scenario, &clock, OWNER, USDC_ASSET, 1000_000000);
        deposit<USDC_TEST>(&mut scenario, &clock, USER, USDC_ASSET, 100_000000);

        test_scenario::next_tx(&mut scenario, USER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            // The position holds half of one USDC unit
            lending_core::logic::decrease_supply_balance_for_testing(&mut stg, USDC_ASSET, USER, 100_000000000 - 500);
            let (supply, _) = storage::get_user_balance(&mut stg, USDC_ASSET, USER);
            assert!(supply == 500, 0);

            incentive_v3::entry_withdraw_v2<USDC_TEST>(
                &clock, &price_oracle, &mut stg, &mut usdc_pool, USDC_ASSET, 1,
                &mut incentive_v2, &mut incentive_v3, &mut system_state, test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(system_state);
            test_scenario::return_shared(usdc_pool);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(stg);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }
}
