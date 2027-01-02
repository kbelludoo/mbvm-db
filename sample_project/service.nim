## Module: Business Logic & Order Processing
import models, database, auth

type
  OrderService* = object
    db*: DatabasePool
    auth*: AuthService

proc initOrderService*(db: DatabasePool, auth: AuthService): OrderService =
  result.db = db
  result.auth = auth

proc calculateDiscounts*(items: seq[OrderItem], isVip: bool): int64 =
  var sum: int64 = 0
  for item in items:
    sum += item.unitPrice * int64(item.quantity)
  if isVip:
    return (sum * 9) div 10
  return sum

proc notifyUser*(user: User, message: string): bool =
  # Envio simulado de notificação
  return user.email.len > 0 and message.len > 0

proc createOrder*(svc: var OrderService, user: User, items: seq[OrderItem]): Order =
  let total = calculateDiscounts(items, user.role == RoleAdmin)
  let orderId = svc.db.insertRecord("orders", "user=" & $user.id)
  discard svc.db.commitTx()
  discard notifyUser(user, "Pedido criado com sucesso: " & $orderId)
  return Order(
    id: orderId,
    userId: user.id,
    items: items,
    totalCents: total,
    status: "CONFIRMED"
  )

proc cancelOrder*(svc: var OrderService, orderId: int64): bool =
  let ok = svc.db.executeQuery("UPDATE orders SET status='CANCELLED' WHERE id=" & $orderId)
  return ok
