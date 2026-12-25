#[test_only]
#[allow(unused_mut_ref)]
module lending_core::bad_debt_withdraw_after_cut_tests {
    use std::vector;
    use sui::address;
    use sui::clock::{Self, Clock};
    use sui::coin::{Self, Coin};
    use sui::test_scenario::{Self, Scenario};
    use sui_system::sui_system::{SuiSystemState};

    use oracle::oracle::{Self, OracleFeederCap, PriceOracle};
    use lending_core::global;
    use lending_core::sup_global;
    use lending_core::manage;
    use lending_core::incentive_v2::{Self, OwnerCap as IncentiveOwnerCap};
    use lending_core::incentive_v3::{Self, Incentive as IncentiveV3};
    use lending_core::logic;
    use lending_core::pool::{Self, Pool, PoolAdminCap};
    use lending_core::eth_test::{ETH_TEST};
    use lending_core::usdt_test::{USDT_TEST};
    use lending_core::storage::{Self, Storage, OwnerCap as StorageOwnerCap, StorageAdminCap};

    // socialize_bad_debt can lower a supply index below 1 ray. These tests check that at any supply
    // index a full withdrawal pays the displayed balance and burns the whole scaled balance.
    // Expected values below were computed offline with the same half-up ray_mul / ray_div.

    const OWNER: address = @0xA;
    const SUPPLIER_A: address = @0xA1;
    const SUPPLIER_B: address = @0xB1;
    const SUPPLIER_C: address = @0xC1;
    const SUPPLIER_D: address = @0xD1;
    const SUPPLIER_E: address = @0xE1;
    const BORROWER_1: address = @0xF1;
    const BORROWER_2: address = @0xF2;

    const USDT: u8 = 0;         // oracle id 0, price 1 USD, 9 decimals
    const ETH: u8 = 1;          // oracle id 1, price 1800 USD, 9 decimals
    const ONE: u256 = 1_000_000_000;
    const RAY: u256 = 1_000_000_000_000_000_000_000_000_000;
    const MAX_U256: u256 = 115792089237316195423570985008687907853269984665640564039457584007913129639935;

    // Scaled deposits at index 1.0 (clock 0, so the scaled balance equals the amount).
    const B_SCALED: u256 = 1_000_000_010;
    const C_SCALED: u256 = 1_234_567_911;
    const E_SCALED: u256 = 2_345_678_906;
    const A_SCALED: u256 = 999_995_419_753_173;   // 1,000,000 USDT minus B, C and E

    fun set_price(scenario: &mut Scenario, clock: &Clock, oracle_id: u8, price: u256) {
        test_scenario::next_tx(scenario, OWNER);
        let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
        let feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(scenario);
        oracle::update_token_price_for_testing(&feeder_cap, clock, &mut price_oracle, oracle_id, price);
        test_scenario::return_to_sender(scenario, feeder_cap);
        test_scenario::return_shared(price_oracle);
    }


    // socialize_bad_debt enters through incentive_v3; the market's Incentive is created on first use
    fun ensure_incentive_v3(scenario: &mut Scenario) {
        test_scenario::next_tx(scenario, OWNER);
        if (test_scenario::has_most_recent_shared<IncentiveV3>()) return;
        let storage_owner_cap = test_scenario::take_from_sender<StorageOwnerCap>(scenario);
        incentive_v2::create_and_transfer_owner(&storage_owner_cap, test_scenario::ctx(scenario));
        test_scenario::return_to_sender(scenario, storage_owner_cap);
        test_scenario::next_tx(scenario, OWNER);
        let owner_cap = test_scenario::take_from_sender<IncentiveOwnerCap>(scenario);
        let storage = test_scenario::take_shared<Storage>(scenario);
        manage::create_incentive_v3_with_storage(&owner_cap, &storage, test_scenario::ctx(scenario));
        test_scenario::return_shared(storage);
        test_scenario::return_to_sender(scenario, owner_cap);
    }

    fun socialize(scenario: &mut Scenario, clock: &Clock, user: address) {
        ensure_incentive_v3(scenario);
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
        let owner_cap = test_scenario::take_from_sender<StorageOwnerCap>(scenario);
        let incentive = test_scenario::take_shared<IncentiveV3>(scenario);
        incentive_v3::socialize_bad_debt<USDT_TEST>(&owner_cap, clock, &price_oracle, &mut storage, &mut incentive, USDT, user, MAX_U256);
        test_scenario::return_shared(incentive);
        test_scenario::return_to_sender(scenario, owner_cap);
        test_scenario::return_shared(price_oracle);
        test_scenario::return_shared(storage);
    }

    fun deposit(scenario: &mut Scenario, clock: &Clock, user: address, amount: u256) {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        logic::execute_deposit_for_testing<USDT_TEST>(clock, &mut storage, USDT, user, amount);
        test_scenario::return_shared(storage);
    }

    // Withdraws `amount` and checks the payout and that nothing is left on the user.
    fun exit(scenario: &mut Scenario, clock: &Clock, user: address, amount: u256, expected_payout: u64) {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
        let withdrawn = logic::execute_withdraw_for_testing<USDT_TEST>(clock, &price_oracle, &mut storage, USDT, user, amount);
        assert!(withdrawn == expected_payout, 0);
        let (scaled_left, _) = storage::get_user_balance(&mut storage, USDT, user);
        assert!(scaled_left == 0, 1);
        let (collaterals, _) = storage::get_user_assets(&storage, user);
        assert!(vector::is_empty(&collaterals), 2);
        test_scenario::return_shared(price_oracle);
        test_scenario::return_shared(storage);
    }

    fun usdt_supply_index(scenario: &mut Scenario): u256 {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let (supply_index, _) = storage::get_index(&mut storage, USDT);
        test_scenario::return_shared(storage);
        supply_index
    }

    fun usdt_scaled(scenario: &mut Scenario, user: address): u256 {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let (scaled, _) = storage::get_user_balance(&mut storage, USDT, user);
        test_scenario::return_shared(storage);
        scaled
    }

    // ------------------------------------------------------------------ end to end

    // Five suppliers, two bad-debt accounts, two cuts, a deposit between the cuts, then everyone
    // leaves. Each full exit returns exactly the displayed balance and leaves nothing behind, and the
    // reserve ends with zero scaled supply and borrow. Clock stays at 0, so only the cuts move the index.
    #[test]
    public fun test_every_supplier_exits_exactly_after_two_cuts() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);
        test_scenario::next_tx(&mut scenario, OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            logic::execute_deposit_for_testing<USDT_TEST>(&clock, &mut storage, USDT, SUPPLIER_A, A_SCALED);
            logic::execute_deposit_for_testing<USDT_TEST>(&clock, &mut storage, USDT, SUPPLIER_B, B_SCALED);
            logic::execute_deposit_for_testing<USDT_TEST>(&clock, &mut storage, USDT, SUPPLIER_C, C_SCALED);
            logic::execute_deposit_for_testing<USDT_TEST>(&clock, &mut storage, USDT, SUPPLIER_E, E_SCALED);
            logic::execute_deposit_for_testing<ETH_TEST>(&clock, &mut storage, ETH, BORROWER_1, 100 * ONE);
            logic::execute_deposit_for_testing<ETH_TEST>(&clock, &mut storage, ETH, BORROWER_2, 100 * ONE);
            logic::execute_borrow_for_testing<USDT_TEST>(&clock, &price_oracle, &mut storage, USDT, BORROWER_1, 50_000 * ONE);
            logic::execute_borrow_for_testing<USDT_TEST>(&clock, &price_oracle, &mut storage, USDT, BORROWER_2, 30_000 * ONE);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(storage);
        };
        // ETH crashes to 0.05 USD: 100 ETH = 5 USD < 10 USD, both borrowers qualify
        set_price(&mut scenario, &clock, ETH, ONE / 20);

        // cut 1: 50,000 of 1,000,000 -> index exactly 0.95 ray
        socialize(&mut scenario, &clock, BORROWER_1);
        assert!(usdt_supply_index(&mut scenario) == 950_000_000_000_000_000_000_000_000, 10);

        // B: displayed 1,000,000,010 * 0.95 = 950,000,009.5, rounded to 950,000,010
        exit(&mut scenario, &clock, SUPPLIER_B, 950_000_010, 950_000_010);

        // D deposits 1,000 USDT at index 0.95
        deposit(&mut scenario, &clock, SUPPLIER_D, 1_000 * ONE);
        assert!(usdt_scaled(&mut scenario, SUPPLIER_D) == 1_052_631_578_947, 11);

        // cut 2: 30,000 over 1,001,051,631,578,937 scaled -> a non-round index
        socialize(&mut scenario, &clock, BORROWER_2);
        assert!(usdt_supply_index(&mut scenario) == 920_031_515_804_353_016_767_399_161, 12);

        // C withdraws its displayed balance
        exit(&mut scenario, &clock, SUPPLIER_C, 1_135_841_387, 1_135_841_387);
        // E withdraws its displayed balance
        exit(&mut scenario, &clock, SUPPLIER_E, 2_158_098_519, 2_158_098_519);
        // D asks for more than it holds: clamped to the balance, so it takes the full-withdraw branch
        exit(&mut scenario, &clock, SUPPLIER_D, 968_454_227_162 + 5, 968_454_227_162);
        // A is the last supplier
        exit(&mut scenario, &clock, SUPPLIER_A, 920_027_301_832_922, 920_027_301_832_922);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (total_supply_scaled, total_borrow_scaled) = storage::get_total_supply(&mut storage, USDT);
            assert!(total_supply_scaled == 0, 13);
            assert!(total_borrow_scaled == 0, 14);
            assert!(storage::get_treasury_balance(&storage, USDT) == 0, 15);
            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // ------------------------------------------------------------------ sweeps

    // Forces the USDT supply index to `index`, then for `count` scaled balances first, first + 997, ...
    // deposits the balance on a fresh account and withdraws exactly its displayed value. Every withdraw
    // must pay the displayed value and leave zero; afterwards the reserve holds nothing.
    fun full_withdraw_sweep(index: u256, first: u256, count: u64) {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);
        test_scenario::next_tx(&mut scenario, OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            storage::update_state_for_testing(&mut storage, USDT, RAY, index, 0, 0);

            let i = 0;
            while (i < count) {
                let user = address::from_u256(0x10000 + (i as u256));
                let scaled = first + (i as u256) * 997;
                storage::increase_supply_balance_for_testing(&mut storage, USDT, user, scaled);
                let displayed = logic::user_collateral_balance(&mut storage, USDT, user);

                let withdrawn = logic::execute_withdraw_for_testing<USDT_TEST>(&clock, &price_oracle, &mut storage, USDT, user, displayed);
                assert!((withdrawn as u256) == displayed, 0);
                let (scaled_left, _) = storage::get_user_balance(&mut storage, USDT, user);
                assert!(scaled_left == 0, 1);
                i = i + 1;
            };

            let (total_supply_scaled, _) = storage::get_total_supply(&mut storage, USDT);
            assert!(total_supply_scaled == 0, 2);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(storage);
        };
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_full_withdraw_sweep_index_0_95() {
        full_withdraw_sweep(950_000_000_000_000_000_000_000_000, 1_000_000_000, 200);
    }

    #[test]
    public fun test_full_withdraw_sweep_index_0_7() {
        full_withdraw_sweep(700_000_000_000_000_000_000_000_000, 1_000_000_000, 200);
    }

    #[test]
    public fun test_full_withdraw_sweep_index_0_5() {
        full_withdraw_sweep(500_000_000_000_000_000_000_000_000, 1_000_000_000, 200);
    }

    #[test]
    public fun test_full_withdraw_sweep_non_round_index() {
        full_withdraw_sweep(612_345_678_912_345_678_912_345_678, 1_000_000_000, 200);
    }

    #[test]
    public fun test_full_withdraw_sweep_non_round_index_large_balances() {
        // displayed values about 6.1e18, inside u64 like every real balance
        full_withdraw_sweep(612_345_678_912_345_678_912_345_678, 10_000_000_000_000_000_000, 200);
    }

    #[test]
    public fun test_full_withdraw_sweep_just_above_floor() {
        full_withdraw_sweep(100_000_100_000_000_000_000_000_000, 1_000_000_000_000, 200);
    }

    #[test]
    public fun test_full_withdraw_sweep_at_floor() {
        full_withdraw_sweep(100_000_000_000_000_000_000_000_000, 1_000_000_000_000, 200);
    }

    // Below the 0.1 ray floor, so not reachable through socialization; kept as rounding stress cases.

    #[test]
    public fun test_full_withdraw_sweep_index_0_0010001() {
        full_withdraw_sweep(1_000_100_000_000_000_000_000_000, 1_000_000_000_000, 200);
    }

    #[test]
    public fun test_full_withdraw_sweep_index_0_001() {
        full_withdraw_sweep(1_000_000_000_000_000_000_000_000, 1_000_000_000_000, 200);
    }

    #[test]
    public fun test_full_withdraw_sweep_index_above_one() {
        full_withdraw_sweep(1_130_000_000_000_000_000_000_000_000, 1_000_000_000, 200);
    }

    // ------------------------------------------------------------------ treasury

    // Treasury holds 1,000,000,010 scaled at index 0.95 (worth 950,000,010). Asking for more withdraws
    // all of it: 950,000,010 is paid out and the scaled treasury balance ends at zero.
    #[test]
    public fun test_full_treasury_withdraw_below_one_ray() {
        let scenario = test_scenario::begin(OWNER);
        sup_global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<ETH_TEST>>(&scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);

            storage::update_state_for_testing(&mut stg, 1, RAY, 950_000_000_000_000_000_000_000_000, 1, 1_000_000_010);
            storage::increase_total_supply_balance_for_testing(&mut stg, 1, 1_000_000_010);
            let coin = coin::mint_for_testing<ETH_TEST>(10_000000000, ctx);
            pool::deposit_for_testing(&mut pool, coin, ctx);

            storage::withdraw_treasury_v2(&storage_admin_cap, &pool_admin_cap, &mut stg, 1, &mut pool, 1_000000000, OWNER, &mut system_state, ctx);

            assert!(storage::get_treasury_balance(&stg, 1) == 0, 0);
            let (total_supply_scaled, total_borrow_scaled) = storage::get_total_supply(&mut stg, 1);
            assert!(total_supply_scaled == 0 && total_borrow_scaled == 0, 1);

            test_scenario::return_shared(pool);
            test_scenario::return_shared(stg);
            test_scenario::return_shared(system_state);
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let c = test_scenario::take_from_sender<Coin<ETH_TEST>>(&scenario);
            assert!(coin::value(&c) == 950_000_010, 2);
            test_scenario::return_to_sender(&scenario, c);
        };

        test_scenario::end(scenario);
    }
}
