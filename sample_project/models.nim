## Module: Models
type
  UserRole* = enum
    RoleGuest
    RoleCustomer
    RoleAdmin

  User* = object
    id*: int64
    username*: string
    email*: string
    passwordHash*: string
    role*: UserRole
    active*: bool

  Product* = object
    id*: int64
    sku*: string
    title*: string
    priceCents*: int64
    stock*: int32

  OrderItem* = object
    productId*: int64
    quantity*: int32
    unitPrice*: int64

  Order* = object
    id*: int64
    userId*: int64
    items*: seq[OrderItem]
    totalCents*: int64
    status*: string

  AuthToken* = object
    token*: string
    userId*: int64
    expiresAt*: int64

  DatabaseConfig* = object
    host*: string
    port*: int
    maxConnections*: int
