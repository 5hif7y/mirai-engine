package hub

import "core:testing"

@(test)
a_full_table_of_rates_forgets_only_what_is_past :: proc(t:^testing.T) {
    rates:Rate_Table
    for i in 0..<len(rates.entries) {
        testing.expect(t,rate_take(&rates,{0=u8(i),1=u8(i>>8)},i64(i),3600,1))
    }
    testing.expect(t,!rate_take(&rates,{},600,3600,1))
    testing.expect(t,rate_take(&rates,{0=3,1=9},601,3600,1))
    testing.expect(t,!rate_take(&rates,{},602,3600,1))
    testing.expect(t,rate_take(&rates,{0=1},603,3600,1))
}
