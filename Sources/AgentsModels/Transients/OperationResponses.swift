//
//  OperationResponses.swift
//  Indice.Agents
//
//  Created by Nikolas Konstantakopoulos on 21/12/26.
//

import Foundation

public struct OperationResponse: APIModel, Hashable {
    public let selectedOperation: String

    public init(selectedOperation: String) {
        self.selectedOperation = selectedOperation
    }
}



public struct UserResponse: APIModel, Hashable {
    public let inputMessage: String

    public init(inputMessage: String) {
        self.inputMessage = inputMessage
    }
}


public struct ChallengeResponse: APIModel, Hashable {
    public let userInput: String

    public init(userInput: String) {
        self.userInput = userInput
    }
}



public struct OtpResponse: APIModel, Hashable {
    public let challengeCode: String
    public let otp: String

    public init(challengeCode: String, otp: String) {
        self.challengeCode = challengeCode
        self.otp = otp
    }
}



public struct PaymentResponse: APIModel, Hashable {
    public let method: String

    public init(method: String) {
        self.method = method
    }
}
