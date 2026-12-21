/// JSON payload of an `application/vnd.indice.payment.stripe+json` part.
public struct StripePayment: APIModel, Hashable {
    public var method: String
    public var caseId: String
    public var publishableKey: String?
    public var session: PaymentSession?
    public var paymentMethodOrder: [String]?

    public init(
        method: String, caseId: String, publishableKey: String? = nil,
        session: PaymentSession? = nil, paymentMethodOrder: [String]? = nil
    ) {
        self.method = method
        self.caseId = caseId
        self.publishableKey = publishableKey
        self.session = session
        self.paymentMethodOrder = paymentMethodOrder
    }
}
