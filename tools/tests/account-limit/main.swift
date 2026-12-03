import Foundation

precondition(canAddAccount(recordCount: 3))
precondition(canAddAccount(recordCount: 4))
precondition(canAddAccount(recordCount: 499))
precondition(!canAddAccount(recordCount: 500))
precondition(!canAddAccount(recordCount: 501))
print("Account limit boundaries passed")
