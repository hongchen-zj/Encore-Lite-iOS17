// A tiny TipKit-named module providing the iOS 26 `View.popoverTip(_:isPresented:attachmentAnchor:arrowEdge:action:)`
// overload (returns `self`, i.e. shows nothing). Compiled with -module-name TipKit so the mangled symbol and the
// opaque type descriptor match what Leica LUX (built with the iOS 26 SDK) imports.
import SwiftUI

public protocol Tip : Identifiable, Sendable {
    var id: String { get }
    var title: Text { get }
    var message: Text? { get }
    var image: Image? { get }
}

public enum Tips {
    public struct Action: Sendable {
        public init() {}
    }
}

extension View {
    public func popoverTip(
        _ tip: (any Tip)?,
        isPresented: Binding<Bool>?,
        attachmentAnchor: PopoverAttachmentAnchor,
        arrowEdge: Edge?,
        action: @escaping @MainActor @Sendable (Tips.Action) -> Void
    ) -> some View {
        self
    }
}
