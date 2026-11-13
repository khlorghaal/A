## Small transport-independent reliable command stream.
## Host transport carries CommandFrame and AckFrame; retries use caller time in ms.
import std/[tables, sequtils]

type
  CommandFrame* = object
    sequence*: uint64
    payload*: seq[byte]
    ageMs*: uint64
  AckFrame* = object
    sequence*: uint64
  Pending* = object
    frame*: CommandFrame
    elapsed*: uint64
    attempts*: uint32
  Sender* = object
    next*: uint64
    retryMs*: uint64
    pending*: Table[uint64, Pending]
  Receiver* = object
    next*: uint64
    buffered*: Table[uint64, CommandFrame]

const
  MaxPending* = 128
  MaxBuffered* = 128
  MaxPayload* = 256

proc initSender*(retryMs = 250'u64): Sender =
  doAssert retryMs > 0
  Sender(next: 1, retryMs: retryMs, pending: initTable[uint64, Pending]())

proc enqueue*(s: var Sender, payload: sink seq[byte]): CommandFrame =
  if payload.len > MaxPayload: raise newException(ValueError, "reliable payload too large")
  if s.pending.len >= MaxPending: raise newException(ValueError, "reliable send queue full")
  if s.next == high(uint64): raise newException(ValueError, "reliable sequence exhausted")
  result = CommandFrame(sequence: s.next, payload: payload)
  inc s.next
  s.pending[result.sequence] = Pending(frame: result, attempts: 1)

proc acknowledge*(s: var Sender, ack: AckFrame): bool =
  result = ack.sequence in s.pending
  s.pending.del(ack.sequence)

proc tick*(s: var Sender, elapsedMs: uint64): seq[CommandFrame] =
  for id in s.pending.keys.toSeq:
    var item = s.pending[id]
    if elapsedMs > high(uint64) - item.frame.ageMs: item.frame.ageMs = high(uint64)
    else: item.frame.ageMs += elapsedMs
    if elapsedMs >= s.retryMs - min(item.elapsed, s.retryMs):
      item.elapsed = 0
      inc item.attempts
      result.add item.frame
    else:
      item.elapsed += elapsedMs
    s.pending[id] = item

proc receive*(r: var Receiver, frame: CommandFrame): tuple[ack: AckFrame, delivered: seq[CommandFrame]] =
  if frame.payload.len > MaxPayload or frame.sequence - min(frame.sequence, r.next) > MaxBuffered: return
  if frame.sequence < r.next:
    result.ack = AckFrame(sequence: frame.sequence)
    return
  if frame.sequence notin r.buffered:
    if r.buffered.len >= MaxBuffered and frame.sequence != r.next: return
    r.buffered[frame.sequence] = frame
  result.ack = AckFrame(sequence: frame.sequence)
  while r.next in r.buffered:
    result.delivered.add r.buffered[r.next]
    r.buffered.del(r.next)
    inc r.next
