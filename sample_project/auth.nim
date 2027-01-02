## Module: Authentication & Permissions
import std/strutils
import models, database

type
  AuthService* = object
    secretKey*: string
    pool*: DatabasePool

proc initAuthService*(secret: string, pool: DatabasePool): AuthService =
  result.secretKey = secret
  result.pool = pool

proc hashPassword*(raw: string): string =
  return "hash_" & raw

proc generateToken*(svc: AuthService, user: User): AuthToken =
  return AuthToken(
    token: "tok_" & user.username & "_" & svc.secretKey,
    userId: user.id,
    expiresAt: 9999999'i64
  )

proc verifyToken*(svc: AuthService, tokenStr: string): bool =
  return tokenStr.len > 10 and tokenStr.contains("tok_")

proc checkPermission*(svc: AuthService, user: User, requiredRole: UserRole): bool =
  return user.active and (user.role >= requiredRole)
