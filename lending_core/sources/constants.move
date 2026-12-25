module lending_core::constants {
    public fun seconds_per_year(): u256 {60 * 60 * 24 * 365}

    // incentive v2 & v3
    public fun option_type_supply(): u8 {1}
    public fun option_type_withdraw(): u8 {2}
    public fun option_type_borrow(): u8 {3}
    public fun option_type_repay(): u8 {4}
    public fun option_type_liquidation(): u8 {5}
    public fun option_type_flash_loan(): u8 {6}
    public fun option_type_claim_reward(): u8 {7}

    // storage
    public fun max_number_of_reserves(): u8 {255}

    // version
    public fun version(): u64 {17}

    public fun FlashLoanMultiple(): u64 {10000}

    public fun percentage_benchmark(): u64 {10000}

    // bad debt socialization
    // An account qualifies as bad debt only if the oracle value of ALL its collateral is below
    // this threshold. Values are in USD with 9 decimals (see calculator::calculate_value), so
    // 10_000_000_000 == 10 USD.
    public fun bad_debt_max_collateral_value(): u256 {10_000_000_000}
    // The supply index may never be cut below this value (0.1 ray). At 0.1 one token unit is at most
    // 10 scaled shares, which keeps the amount-to-share rounding small.
    public fun bad_debt_min_supply_index(): u256 {100_000_000_000_000_000_000_000_000}
    // Maximum loss a single socialization call may push onto suppliers, as a fraction of the
    // reserve's total supply value, in units of percentage_benchmark(): 500 / 10000 == 5%.
    public fun bad_debt_max_socialize_ratio(): u64 {500}
}