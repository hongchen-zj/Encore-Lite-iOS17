// Minis local shim: provide the iOS 26 TipKit.TipView initializer with isPresented on iOS 17.
// The symbol is the exact mangled name Leica LUX imports (weak) from TipKit.
import SwiftUI
import TipKit

@MainActor
@_silgen_name("_$s6TipKit0A4ViewV_11isPresented9arrowEdge6actionACyAA03AnyA0VGAA0A0_pSg_7SwiftUI7BindingVySbGSgAL0G0OSgyAA4TipsO6ActionVctcAHRszrlufC")
public func minis_TipView_init(
    _ tip: (any Tip)?,
    isPresented: Binding<Bool>?,
    arrowEdge: Edge?,
    action: @escaping @MainActor @Sendable (Tips.Action) -> Void
) -> TipView<AnyTip> {
    if let tip {
        return TipView(AnyTip(tip), arrowEdge: arrowEdge, action: action)
    }
    return TipView(AnyTip(MinisNeverTip()), arrowEdge: arrowEdge, action: action)
}

struct MinisNeverTip: Tip {
    var title: Text { Text("") }
}
