//
//  ChatTopic.swift
//  Indice.Agents
//
//  Created by Nikolas Konstantakopoulos on 21/12/26.
//

import Foundation

public struct ChatTopic: APIModel, Hashable {
    public var referenceId: String?
    public var referenceType: String?

    public init(
        referenceId: String? = nil,
        referenceType: String? = nil
    ) {
        self.referenceId = referenceId
        self.referenceType = referenceType
    }
}
