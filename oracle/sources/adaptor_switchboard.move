// The Switchboard provider is deprecated. Every function is an abort stub kept for upgrade compatibility.
module oracle::adaptor_switchboard {
    use switchboard::aggregator::{Aggregator};

    #[allow(unused_variable)]
    public fun get_price_native(_aggregator: &Aggregator): (u128, u8, u64) {
        abort 0
    }

    #[allow(unused_variable)]
    public fun get_price_to_target_decimal(_aggregator: &Aggregator, _target_decimal: u8): (u256, u64) {
        abort 0
    }

    #[allow(unused_variable)]
    public fun get_identifier_to_vector(_aggregator: &Aggregator): vector<u8> {
        abort 0
    }

    #[allow(unused_variable)]
    public fun get_aggregator_id(_aggregator: &Aggregator): address {
        abort 0
    }
}
