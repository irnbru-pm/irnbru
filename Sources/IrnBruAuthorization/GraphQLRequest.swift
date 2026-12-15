import GraphQL

public func graphQLRequestIsReadOnly(
    query: String,
    operationName: String? = nil
) -> Bool {
    graphQLClassification(query: query, operationName: operationName) == .readOnly
}

func graphQLClassification(query: String, operationName: String?) -> SecretGateRequestClassification {
    guard let document = try? parse(source: query) else { return .unknown }

    let operations = document.definitions.compactMap { definition in
        definition as? OperationDefinition
    }

    let operation: OperationDefinition
    if let operationName {
        let matches = operations.filter { $0.name?.value == operationName }
        guard matches.count == 1, let match = matches.first else { return .unknown }
        operation = match
    } else {
        guard operations.count == 1, let onlyOperation = operations.first else { return .unknown }
        operation = onlyOperation
    }

    switch operation.operation {
    case .query: return .readOnly
    case .mutation: return .mutating
    default: return .unknown
    }
}
