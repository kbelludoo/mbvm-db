## Module: API & Executable Entrypoint
import models, database, auth, service

proc handleLogin*(authSvc: AuthService, username, password: string): string =
  let dummyUser = User(id: 1, username: username, role: RoleCustomer, active: true)
  let token = authSvc.generateToken(dummyUser)
  return token.token

proc handleCheckout*(orderSvc: var OrderService, user: User, items: seq[OrderItem]): string =
  let order = orderSvc.createOrder(user, items)
  return "Order ID: " & $order.id & " - Status: " & order.status

proc startServer*() =
  let cfg = DatabaseConfig(host: "localhost", port: 5432, maxConnections: 10)
  var pool = initDatabasePool(cfg)
  let authSvc = initAuthService("secret123", pool)
  var orderSvc = initOrderService(pool, authSvc)

  let u = User(id: 42, username: "dev", role: RoleCustomer, active: true)
  let tok = handleLogin(authSvc, "dev", "123456")
  let items = @[OrderItem(productId: 1, quantity: 2, unitPrice: 5000)]
  let res = handleCheckout(orderSvc, u, items)
  echo "⚡ [API ONLINE] Token: ", tok[0..10], "... | Resposta: ", res

when isMainModule:
  startServer()
