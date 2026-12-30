// Swift 6.2 default implementation of AsyncIteratorProtocol.next() async throws(Failure) -> Element?
// (the typed-throws overload, available since iOS 18's Swift stdlib).
//
// iOS 17.2's libswiftCore lacks it. EncoreApps16 redirects the GOT slot to
// _encore_async_stub which zeroes the result; for an iterator whose Element is
// itself Optional (e.g. Observation.Observations<UIImage?, Never>), zero means
// .some(nil), not nil, so a `for await` loop spins forever re-yielding nil.
//
// This stand-in returns a properly encoded nil (sequence finished) so such
// loops terminate instead of spinning.
@available(iOS 18.0, macCatalyst 18.0, macOS 15.0, *)
extension AsyncIteratorProtocol {
    @_silgen_name("$sScIsE4next7ElementQzSgyYa7FailureQzYKF")
    public mutating func _minisNextTypedDefault() async throws(Failure) -> Element? {
        return nil
    }
}
