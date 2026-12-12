-- SPDX-License-Identifier: MPL-2.0
module Gossamer.ABI.FrameSession

%default total

||| Version 1 uses Wasm i32 slot IDs, scoped to one launcher store.
||| A slot code denotes an event or a checked lease depending on the import.
public export
data FrameSlot = FrameOne | FrameTwo

public export
slotCode : FrameSlot -> Int32
slotCode FrameOne = 1
slotCode FrameTwo = 2

public export
decodeSlot : Int32 -> Maybe FrameSlot
decodeSlot 1 = Just FrameOne
decodeSlot 2 = Just FrameTwo
decodeSlot _ = Nothing

export
slotRoundTrip : (slot : FrameSlot) -> decodeSlot (slotCode slot) = Just slot
slotRoundTrip FrameOne = Refl
slotRoundTrip FrameTwo = Refl

public export
peer : FrameSlot -> FrameSlot
peer FrameOne = FrameTwo
peer FrameTwo = FrameOne

||| The Ephapax side retires the lease corresponding to the observed close.
||| After the first acknowledgement, only the surviving lease is eligible.
public export
data SessionPhase
  = BothOpen
  | WaitingFor FrameSlot
  | Finished

public export
afterRetire : SessionPhase -> FrameSlot -> Maybe SessionPhase
afterRetire BothOpen closed = Just (WaitingFor (peer closed))
afterRetire (WaitingFor FrameOne) FrameOne = Just Finished
afterRetire (WaitingFor FrameTwo) FrameTwo = Just Finished
afterRetire _ _ = Nothing

export
sameSlotCannotRetireTwice : (slot : FrameSlot) ->
  afterRetire (WaitingFor (peer slot)) slot = Nothing
sameSlotCannotRetireTwice FrameOne = Refl
sameSlotCannotRetireTwice FrameTwo = Refl

||| Channel codes occupy a separate namespace from view and event codes.
public export
channelCode : FrameSlot -> Int32
channelCode FrameOne = 257
channelCode FrameTwo = 258

public export
data LayoutIntent = Clip | Unclip | Merge | Split | Reset

public export
intentCode : LayoutIntent -> Int32
intentCode Clip = 3
intentCode Unclip = 4
intentCode Merge = 5
intentCode Split = 6
intentCode Reset = 7

public export
data Relationship = Independent | Clipped | Merged

||| A transition commits after the native effect acknowledges success.
public export
afterLayout : Relationship -> LayoutIntent -> Maybe Relationship
afterLayout Independent Clip = Just Clipped
afterLayout Clipped Unclip = Just Independent
afterLayout Clipped Merge = Just Merged
afterLayout Merged Split = Just Independent
afterLayout _ Reset = Just Independent
afterLayout _ _ = Nothing

export
requiresClipBeforeMerge : afterLayout Independent Merge = Nothing
requiresClipBeforeMerge = Refl
