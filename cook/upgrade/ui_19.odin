package upgrade

import "mirai:asset"

// Missing states and sets are empty tables. Typed node reads zero the new set range.
@(private)
ui_18 :: proc(doc:^asset.Document,c:^Context) -> asset.Error {
    return .None
}
