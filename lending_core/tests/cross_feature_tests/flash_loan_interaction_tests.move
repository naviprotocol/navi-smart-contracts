// Verifies how flash loans interact with the core lending flows:
// non-interference with open borrow positions, and the receipt guards
// (pause, wrong user, short repayment).
//
// Setup from base_sui::initial_protocol(_, _, false) (no pool manager):
//   SUI asset 0, flash-loan fees per 10000: 16 to suppliers, 4 to treasury
#[test_only]
module lending_core::flash_loan_interaction_tests {
    use sui::balance;
    use sui::clock::{Self, Clock};
    use sui::coin::{Self};
    use sui::sui::{SUI};
    use sui::transfer;
    use sui::test_scenario::{Self, Scenario};

    use oracle::oracle::{PriceOracle};
    use lending_core::base_sui;
    use lending_core::lending;
    use lending_core::logic;
    use lending_core::pool::{Pool};
    use lending_core::storage::{Self, Storage, OwnerCap as StorageOwnerCap};
    use lending_core::flash_loan::{Config as FlashLoanConfig, Receipt};
    use lending_core::usdc_test::{USDC_TEST};
    use lending_core::base_lending_tests::{Self};

    const OWNER: address = @0xA;
    const SUPPLIER: address = @0xA1;
    const BORROWER: address = @0xB2;
    const FLASH_USER: address = @0xF1;

    const RAY: u256 = 1_000000000_000000000_000000000;

    const SUI_ASSET: u8 = 0;
    const USDC_ASSET: u8 = 1;

    #[test_only]
    fun setup_with_liquidity(scenario: &mut Scenario, clock: &Clock) {
        base_sui::initial_protocol(scenario, clock, false);

        test_scenario::next_tx(scenario, SUPPLIER);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(scenario);
            let deposit_coin = coin::mint_for_testing<SUI>(100_000000000, test_scenario::ctx(scenario));
            base_lending_tests::base_deposit_for_testing(scenario, clock, &mut pool, deposit_coin, SUI_ASSET, 100_000000000);
            test_scenario::return_shared(pool);
        };
    }

    #[test_only]
    fun take_flash_loan(scenario: &mut Scenario, user: address, amount: u64): (balance::Balance<SUI>, Receipt<SUI>) {
        test_scenario::next_tx(scenario, user);
        let config = test_scenario::take_shared<FlashLoanConfig>(scenario);
        let pool = test_scenario::take_shared<Pool<SUI>>(scenario);

        let (loan_balance, receipt) = lending::flash_loan_with_ctx<SUI>(&config, &mut pool, amount, test_scenario::ctx(scenario));
        assert!(balance::value(&loan_balance) == amount, 100);

        test_scenario::return_shared(pool);
        test_scenario::return_shared(config);
        (loan_balance, receipt)
    }

    // A flash loan must not move an open borrow position by a single unit
    #[test]
    public fun test_flash_loan_does_not_affect_open_borrow_position() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        setup_with_liquidity(&mut scenario, &clock);

        // BORROWER: 200 USDC collateral, 40 SUI debt
        test_scenario::next_tx(&mut scenario, BORROWER);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let deposit_coin = coin::mint_for_testing<USDC_TEST>(200_000000, test_scenario::ctx(&mut scenario));
            base_lending_tests::base_deposit_for_testing(&mut scenario, &clock, &mut pool, deposit_coin, USDC_ASSET, 200_000000);
            test_scenario::return_shared(pool);
        };
        test_scenario::next_tx(&mut scenario, BORROWER);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            base_lending_tests::base_borrow_for_testing(&mut scenario, &clock, &mut pool, SUI_ASSET, 40_000000000);
            test_scenario::return_shared(pool);
        };

        // Flash loan 30 SUI and repay immediately with the 0.06 SUI fee
        let (loan_balance, receipt) = take_flash_loan(&mut scenario, FLASH_USER, 30_000000000);
        test_scenario::next_tx(&mut scenario, FLASH_USER);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            balance::join(&mut loan_balance, balance::create_for_testing<SUI>(60000000));
            let excess = lending::flash_repay_with_ctx<SUI>(&clock, &mut storage, &mut pool, receipt, loan_balance, test_scenario::ctx(&mut scenario));
            balance::destroy_zero(excess);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // Debt and borrow index untouched
            let (_, borrower_debt) = storage::get_user_balance(&mut storage, SUI_ASSET, BORROWER);
            assert!(borrower_debt == 40_000000000, 0);
            let (supply_index, borrow_index) = storage::get_index(&mut storage, SUI_ASSET);
            assert!(borrow_index == RAY, 1);

            // Only the supply side moved: 0.048 / 100 = +0.00048
            assert!(supply_index == 1000480000000000000000000000, 2);
            assert!(logic::user_collateral_balance(&mut storage, SUI_ASSET, SUPPLIER) == 100_048000000, 3);

            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(clock);
    }

    // Pausing the market blocks flash loans: repayment aborts, so the whole
    // transaction reverts
    #[test]
    #[expected_failure(abort_code = 1500, location = lending_core::storage)]
    public fun test_flash_loan_blocked_when_paused() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        setup_with_liquidity(&mut scenario, &clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let owner_cap = test_scenario::take_from_sender<StorageOwnerCap>(&scenario);
            storage::set_pause(&owner_cap, &mut storage, true);
            test_scenario::return_to_sender(&scenario, owner_cap);
            test_scenario::return_shared(storage);
        };

        let (loan_balance, receipt) = take_flash_loan(&mut scenario, FLASH_USER, 50_000000000);

        test_scenario::next_tx(&mut scenario, FLASH_USER);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            balance::join(&mut loan_balance, balance::create_for_testing<SUI>(100000000));
            let excess = lending::flash_repay_with_ctx<SUI>(&clock, &mut storage, &mut pool, receipt, loan_balance, test_scenario::ctx(&mut scenario));
            balance::destroy_zero(excess);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(clock);
    }

    // The receipt is bound to the borrower: repaying through an account cap
    // with a different owner is rejected
    #[test]
    #[expected_failure(abort_code = 2002, location = lending_core::flash_loan)]
    public fun test_flash_repay_by_other_user_rejected() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        setup_with_liquidity(&mut scenario, &clock);

        let (loan_balance, receipt) = take_flash_loan(&mut scenario, FLASH_USER, 50_000000000);

        test_scenario::next_tx(&mut scenario, FLASH_USER);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);
            let cap = lending::create_account(ctx); // owner != FLASH_USER

            balance::join(&mut loan_balance, balance::create_for_testing<SUI>(100000000));
            let excess = lending::flash_repay_with_account_cap<SUI>(&clock, &mut storage, &mut pool, receipt, loan_balance, &cap);
            balance::destroy_zero(excess);

            transfer::public_transfer(cap, FLASH_USER);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(clock);
    }

    // Repaying one unit less than principal + fees is rejected
    #[test]
    #[expected_failure(abort_code = 1503, location = lending_core::flash_loan)]
    public fun test_flash_repay_short_one_unit_rejected() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        setup_with_liquidity(&mut scenario, &clock);

        let (loan_balance, receipt) = take_flash_loan(&mut scenario, FLASH_USER, 50_000000000);

        test_scenario::next_tx(&mut scenario, FLASH_USER);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // fee is 0.1 SUI: join one unit less
            balance::join(&mut loan_balance, balance::create_for_testing<SUI>(99999999));
            let excess = lending::flash_repay_with_ctx<SUI>(&clock, &mut storage, &mut pool, receipt, loan_balance, test_scenario::ctx(&mut scenario));
            balance::destroy_zero(excess);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(clock);
    }
}
