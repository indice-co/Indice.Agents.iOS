/// JSON payload of an `application/vnd.indice.payment.viva+json` part.
public struct VivaPayment: APIModel, Hashable {
    public var method: String
    public var caseId: String
    public var session: PaymentSession?

    public init(method: String, caseId: String, session: PaymentSession? = nil) {
        self.method = method
        self.caseId = caseId
        self.session = session
    }
}
