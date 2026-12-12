-- SPDX-License-Identifier: MPL-2.0
-- Capability registry model for the Ephapax-first slice.
-- Model proof only: this does not prove Zig or Ephapax implementation
-- conformance. Runtime parity remains Provisionally-Proven at best.
module Gossamer.Ephapax.CapabilityModel

%default total

public export
data Kind = Filesystem | Network | Shell | Clipboard | Notification | Tray | Groove

public export
Eq Kind where
  Filesystem == Filesystem = True
  Network == Network = True
  Shell == Shell = True
  Clipboard == Clipboard = True
  Notification == Notification = True
  Tray == Tray = True
  Groove == Groove = True
  _ == _ = False

public export
kindCode : Kind -> Nat
kindCode Filesystem = 0
kindCode Network = 1
kindCode Shell = 2
kindCode Clipboard = 3
kindCode Notification = 4
kindCode Tray = 5
kindCode Groove = 6

public export
kindFromCode : Nat -> Maybe Kind
kindFromCode 0 = Just Filesystem
kindFromCode 1 = Just Network
kindFromCode 2 = Just Shell
kindFromCode 3 = Just Clipboard
kindFromCode 4 = Just Notification
kindFromCode 5 = Just Tray
kindFromCode 6 = Just Groove
kindFromCode _ = Nothing

public export
Token : Type
Token = Nat

public export
Registry : Type
Registry = List (Token, Kind)

public export
lookupKind : Token -> Registry -> Maybe Kind
lookupKind _ [] = Nothing
lookupKind t ((x, k) :: rest) = if t == x then Just k else lookupKind t rest

public export
authorised : Token -> Kind -> Registry -> Bool
authorised t required reg =
  case lookupKind t reg of
    Just k => k == required
    Nothing => False

public export
grant : Token -> Kind -> Nat -> Registry -> Maybe Registry
grant t k maxLive reg =
  if t == 0 then Nothing
  else if length reg >= maxLive then Nothing
  else case lookupKind t reg of
         Just _ => Nothing
         Nothing => Just ((t, k) :: reg)

public export
revoke : Token -> Registry -> Registry
revoke _ [] = []
revoke t ((x, k) :: rest) = if t == x then revoke t rest else (x, k) :: revoke t rest

public export
setMaxAllowed : Nat -> Nat -> Bool
setMaxAllowed live requested = requested >= 1 && requested >= live

-- Concrete scenario witnesses (GOS-CAP-001/003/006/007 shape).
public export
cap001 : authorised 1 Filesystem [(1, Filesystem)] = True
cap001 = Refl

public export
cap003 : authorised 1 Filesystem (revoke 1 [(1, Filesystem)]) = False
cap003 = Refl

public export
cap006 : grant 2 Shell 1 [(1, Filesystem)] = Nothing
cap006 = Refl

public export
cap007 : setMaxAllowed 2 1 = False
cap007 = Refl

public export
invalidKind : kindFromCode 99 = Nothing
invalidKind = Refl
