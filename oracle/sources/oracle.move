#[allow(lint(self_transfer))]
module oracle::oracle {
    use std::vector;
    use sui::transfer;
    use sui::event::emit;
    use sui::object::{Self, UID};
    use sui::table::{Self, Table};
    use sui::dynamic_field;
    use sui::clock::{Self, Clock};
    use sui::tx_context::{Self, TxContext};

    use oracle::oracle_error::{Self as error};
    use oracle::oracle_version::{Self as version};
    use oracle::oracle_constants::{Self as constants};

    friend oracle::oracle_pro;
    friend oracle::oracle_manage;

    struct OracleAdminCap has key, store {
        id: UID,
    }

    struct OracleFeederCap has key, store {
        id: UID,
    }

    struct PriceOracle has key {
        id: UID,
        version: u64,
        update_interval: u64,
        price_oracles: Table<u8, Price>,
    }

    struct Price has store {
        value: u256,
        decimal: u8,
        timestamp: u64
    }

    // Events
    struct PriceUpdated has copy, drop {
        price_oracle: address,
        id: u8,
        price: u256,
        last_price: u256,
        update_at: u64,
        last_update_at: u64,
    }

    // Composite assets: any asset priced as (its own feed) x (a ratio feed), e.g. an LST over SUI with a
    // Pyth redemption-rate feed, or a yield-bearing stablecoin over its underlying. The asset keeps its own
    // oracle id and feed; a second oracle id holds the ratio. get_token_price multiplies the two at read
    // time, so the ratio never drifts with update order. A ratio id is never served as a price on its own.
    struct COMPOSITE_KEY has copy, drop, store {}   // Table<u8, u8>: asset id -> ratio id
    struct RATIO_KEY has copy, drop, store {}       // Table<u8, u8>: ratio id -> asset id

    struct CompositeSet has copy, drop {
        price_oracle: address,
        id: u8,
        ratio_id: u8,
    }

    struct CompositeRemoved has copy, drop {
        price_oracle: address,
        id: u8,
        ratio_id: u8,
    }

    fun init(ctx: &mut TxContext) {
        transfer::public_transfer(OracleAdminCap {id: object::new(ctx)}, tx_context::sender(ctx));

        transfer::share_object(PriceOracle {
            id: object::new(ctx),
            version: version::this_version(),
            price_oracles: table::new(ctx),
            update_interval: constants::default_update_interval(),
        });
    }

    // Disabled. Kept as an abort stub for upgrade compatibility.
    #[allow(unused_variable)]
    public fun create_feeder(_: &OracleAdminCap, _ctx: &mut TxContext) {
        abort 0
    }

    public fun destroy_feeder_cap(cap: OracleFeederCap) {
        let OracleFeederCap { id } = cap;
        object::delete(id);
    }

    fun version_verification(oracle: &PriceOracle) {
        version::pre_check_version(oracle.version)
    }

    #[allow(unused_variable, unused_mut_parameter)]
    entry fun version_migrate(_: &OracleAdminCap, oracle: &mut PriceOracle) {
        abort 0
    }

    public(friend) fun oracle_version_migrate(_: &OracleAdminCap, oracle: &mut PriceOracle) {
        assert!(oracle.version <= version::this_version(), error::not_available_version());
        oracle.version = version::this_version();
    }


    public entry fun set_update_interval(
        _: &OracleAdminCap,
        price_oracle: &mut PriceOracle,
        update_interval: u64,
    ) {
        version_verification(price_oracle);
        assert!(update_interval > 0, error::invalid_value());
        price_oracle.update_interval = update_interval;
    }

    public entry fun register_token_price(
        _: &OracleAdminCap,
        clock: &Clock,
        price_oracle: &mut PriceOracle,
        oracle_id: u8,
        token_price: u256,
        price_decimal: u8,
    ) {
        version_verification(price_oracle);
        
        // default limit = 16
        // prices from providers are u64 and u128
        //  -> will be converted to u256 that allows max 78 digits
        // 16 decimals will not cause overflow 
        assert!(price_decimal <= constants::default_decimal_limit() && price_decimal > 0, error::invalid_value());
        let price_oracles = &mut price_oracle.price_oracles;
        assert!(!table::contains(price_oracles, oracle_id), error::oracle_already_exist());
        table::add(price_oracles, oracle_id, Price {
            value: token_price,
            decimal: price_decimal,
            timestamp: clock::timestamp_ms(clock)
        })
    }

    // function to internally update prices by oracle_pro 
    public(friend) fun update_price(clock: &Clock, price_oracle: &mut PriceOracle, oracle_id: u8, token_price: u256) {
        version_verification(price_oracle);

        let price_oracles = &mut price_oracle.price_oracles;
        assert!(table::contains(price_oracles, oracle_id), error::non_existent_oracle());

        let price = table::borrow_mut(price_oracles, oracle_id);
        let now = clock::timestamp_ms(clock);
        emit(PriceUpdated {
            price_oracle: object::uid_to_address(&price_oracle.id),
            id: oracle_id,
            price: token_price,
            last_price: price.value,
            update_at: now,
            last_update_at: price.timestamp,
        });

        price.value = token_price;
        price.timestamp = now;
    }

    // Disabled. Kept as an abort stub for upgrade compatibility.
    #[allow(unused_variable)]
    public entry fun update_token_price(
        _: &OracleFeederCap,
        _clock: &Clock,
        _price_oracle: &mut PriceOracle,
        _oracle_id: u8,
        _token_price: u256,
    ) {
        abort 0
    }

    // Disabled. Kept as an abort stub for upgrade compatibility.
    #[allow(unused_variable)]
    public entry fun update_token_price_batch(
        _: &OracleFeederCap,
        _clock: &Clock,
        _price_oracle: &mut PriceOracle,
        _oracle_ids: vector<u8>,
        _token_prices: vector<u256>,
    ) {
        abort 0
    }

    // Binds asset `oracle_id` to its ratio feed `ratio_id`: from this call on the asset reads own x ratio,
    // which reprices every account holding it at once. When several assets are repriced, bind all of them
    // in one PTB, with their own feeds and ratio feeds updated earlier in the same PTB, so that all
    // prices change together. The same applies to remove_composite.
    public entry fun set_composite(_: &OracleAdminCap, price_oracle: &mut PriceOracle, oracle_id: u8, ratio_id: u8, ctx: &mut TxContext) {
        version_verification(price_oracle);
        assert!(table::contains(&price_oracle.price_oracles, oracle_id) && table::contains(&price_oracle.price_oracles, ratio_id), error::non_existent_oracle());
        assert!(oracle_id != ratio_id && !is_ratio(price_oracle, oracle_id) && !is_composite(price_oracle, ratio_id) && !is_ratio(price_oracle, ratio_id), error::invalid_value());
        // Ratio ids live in a reserved range (200..=255) and asset ids below it, so a mistyped or
        // swapped id can never turn a live asset's price into a ratio.
        assert!(oracle_id < 200 && ratio_id >= 200, error::invalid_value());

        if (!dynamic_field::exists_(&price_oracle.id, COMPOSITE_KEY {})) {
            dynamic_field::add(&mut price_oracle.id, COMPOSITE_KEY {}, table::new<u8, u8>(ctx));
            dynamic_field::add(&mut price_oracle.id, RATIO_KEY {}, table::new<u8, u8>(ctx));
        };
        let composites: &mut Table<u8, u8> = dynamic_field::borrow_mut(&mut price_oracle.id, COMPOSITE_KEY {});
        if (table::contains(composites, oracle_id)) {
            let old_ratio_id = table::remove(composites, oracle_id);
            table::remove(dynamic_field::borrow_mut<RATIO_KEY, Table<u8, u8>>(&mut price_oracle.id, RATIO_KEY {}), old_ratio_id);
            let composites: &mut Table<u8, u8> = dynamic_field::borrow_mut(&mut price_oracle.id, COMPOSITE_KEY {});
            table::add(composites, oracle_id, ratio_id);
        } else {
            table::add(composites, oracle_id, ratio_id);
        };
        table::add(dynamic_field::borrow_mut<RATIO_KEY, Table<u8, u8>>(&mut price_oracle.id, RATIO_KEY {}), ratio_id, oracle_id);
        emit(CompositeSet {price_oracle: object::uid_to_address(&price_oracle.id), id: oracle_id, ratio_id});
    }

    public entry fun remove_composite(_: &OracleAdminCap, price_oracle: &mut PriceOracle, oracle_id: u8) {
        version_verification(price_oracle);
        let ratio_id = table::remove(dynamic_field::borrow_mut<COMPOSITE_KEY, Table<u8, u8>>(&mut price_oracle.id, COMPOSITE_KEY {}), oracle_id);
        table::remove(dynamic_field::borrow_mut<RATIO_KEY, Table<u8, u8>>(&mut price_oracle.id, RATIO_KEY {}), ratio_id);
        emit(CompositeRemoved {price_oracle: object::uid_to_address(&price_oracle.id), id: oracle_id, ratio_id});
    }

    public fun is_composite(price_oracle: &PriceOracle, oracle_id: u8): bool {
        dynamic_field::exists_(&price_oracle.id, COMPOSITE_KEY {})
            && table::contains(dynamic_field::borrow<COMPOSITE_KEY, Table<u8, u8>>(&price_oracle.id, COMPOSITE_KEY {}), oracle_id)
    }

    public fun is_ratio(price_oracle: &PriceOracle, oracle_id: u8): bool {
        dynamic_field::exists_(&price_oracle.id, RATIO_KEY {})
            && table::contains(dynamic_field::borrow<RATIO_KEY, Table<u8, u8>>(&price_oracle.id, RATIO_KEY {}), oracle_id)
    }

    public fun composite_ratio_id(price_oracle: &PriceOracle, oracle_id: u8): u8 {
        *table::borrow(dynamic_field::borrow<COMPOSITE_KEY, Table<u8, u8>>(&price_oracle.id, COMPOSITE_KEY {}), oracle_id)
    }

    public fun get_token_price(
        clock: &Clock,
        price_oracle: &PriceOracle,
        oracle_id: u8
    ): (bool, u256, u8) {
        version_verification(price_oracle);

        let (valid, value, decimal) = raw_token_price(clock, price_oracle, oracle_id);
        if (is_ratio(price_oracle, oracle_id)) {
            return (false, value, decimal)
        };
        if (!is_composite(price_oracle, oracle_id)) {
            return (valid, value, decimal)
        };
        let (ratio_valid, ratio, ratio_decimal) = raw_token_price(clock, price_oracle, composite_ratio_id(price_oracle, oracle_id));
        (valid && ratio_valid, value * ratio / (sui::math::pow(10, ratio_decimal) as u256), decimal)
    }

    fun raw_token_price(clock: &Clock, price_oracle: &PriceOracle, oracle_id: u8): (bool, u256, u8) {
        let price_oracles = &price_oracle.price_oracles;
        assert!(table::contains(price_oracles, oracle_id), error::non_existent_oracle());

        let token_price = table::borrow(price_oracles, oracle_id);
        let current_ts = clock::timestamp_ms(clock);

        let valid = false;
        if (token_price.value > 0 && current_ts - token_price.timestamp <= price_oracle.update_interval) {
            valid = true;
        };
        (valid, token_price.value, token_price.decimal)
    }

    public fun price_object(price_oracle: &PriceOracle, oracle_id: u8): &Price {
        assert!(table::contains(&price_oracle.price_oracles, oracle_id), error::price_oracle_not_found());

        table::borrow(&price_oracle.price_oracles, oracle_id)
    }

    public fun decimal(price_oracle: &mut PriceOracle, oracle_id: u8): u8 {
        let price = price_object(price_oracle, oracle_id);

        price.decimal
    }

    public fun safe_decimal(price_oracle: &PriceOracle, oracle_id: u8): u8 {
        let price = price_object(price_oracle, oracle_id);

        price.decimal
    }

    #[test_only]
    public fun init_for_testing(ctx: &mut TxContext) {
        transfer::public_transfer(OracleAdminCap {id: object::new(ctx)}, tx_context::sender(ctx));
        transfer::public_transfer(OracleFeederCap {id: object::new(ctx)}, tx_context::sender(ctx));


        transfer::share_object(PriceOracle {
            id: object::new(ctx),
            version: version::this_version(),
            price_oracles: table::new(ctx),
            update_interval: constants::default_update_interval()
        });
    }

    #[test_only]
    public fun update_token_price_for_testing(
        _: &OracleFeederCap,
        clock: &Clock,
        price_oracle: &mut PriceOracle,
        oracle_id: u8,
        token_price: u256,
    ) {
        version_verification(price_oracle);

        let price_oracles = &mut price_oracle.price_oracles;
        assert!(table::contains(price_oracles, oracle_id), error::non_existent_oracle());
        let price = table::borrow_mut(price_oracles, oracle_id);
        price.value = token_price;
        price.timestamp = clock::timestamp_ms(clock);
    }

    #[test_only]
    public fun update_token_price_batch_for_testing(
        cap: &OracleFeederCap,
        clock: &Clock,
        price_oracle: &mut PriceOracle,
        oracle_ids: vector<u8>,
        token_prices: vector<u256>,
    ) {
        let len = vector::length(&oracle_ids);
        assert!(len == vector::length(&token_prices), error::price_length_not_match());
        let i = 0;
        while (i < len) {
            update_token_price_for_testing(cap, clock, price_oracle, *vector::borrow(&oracle_ids, i), *vector::borrow(&token_prices, i));
            i = i + 1;
        }
    }

    #[test_only]
    public fun version_verification_for_testing(oracle: &PriceOracle) {
        version::pre_check_version(oracle.version)
    }

    #[test_only]
    public fun set_version_for_testing(oracle: &mut PriceOracle, version: u64) {
        oracle.version = version;
    }

    // Runs the real init (init_for_testing also mints an OracleFeederCap), so tests can check a fresh publish.
    #[test_only]
    public fun init_production_for_testing(ctx: &mut TxContext) {
        init(ctx)
    }
}