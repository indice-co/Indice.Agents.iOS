import Foundation

/// A payment attempt embedded in a Stripe or Viva message part.
public struct PaymentSession: APIModel, Hashable, Identifiable {
    public enum AuthorizationStatus: String, APIModel, Hashable {
        case created = "Created"
        case succeeded = "Succeeded"
        case failed = "Failed"
        case cancelled = "Cancelled"
    }

    public var id: UUID
    public var caseId: String
    public var conversationId: UUID
    public var provider: String
    /// Sensitive provider data. Keep it out of message previews and logs.
    public var paymentSessionSecret: String?
    public var paymentAuthorizationStatus: AuthorizationStatus
    /// Amount in major currency units.
    public var amount: Decimal
    public var currency: String

    public init(
        id: UUID, caseId: String, conversationId: UUID, provider: String,
        paymentSessionSecret: String? = nil, paymentAuthorizationStatus: AuthorizationStatus,
        amount: Decimal, currency: String
    ) {
        self.id = id
        self.caseId = caseId
        self.conversationId = conversationId
        self.provider = provider
        self.paymentSessionSecret = paymentSessionSecret
        self.paymentAuthorizationStatus = paymentAuthorizationStatus
        self.amount = amount
        self.currency = currency
    }
}
