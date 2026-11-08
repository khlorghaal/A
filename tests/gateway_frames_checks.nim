## Test map: split/coalesced and bytewise frames; binary/empty bodies; EOF and limits.
import ../src/gateway_frames

let wire = frame("hello\0world", 32) & frame("", 32) & frame("last", 32)
for split in 0..wire.len:
  var r = initFrameReader(32)
  var got: seq[string]
  let take = proc(body: string) = got.add body
  r.feed(wire[0..<split], take)
  r.feed(wire[split..<wire.len], take)
  r.finish()
  doAssert got == @["hello\0world", "", "last"]
# Fragmentation boundaries include every possible two-chunk split.
block bytewise:
  var r = initFrameReader(32)
  var got: seq[string]
  for c in wire: r.feed($c, proc(body: string) = got.add body)
  r.finish()
  doAssert got.len == 3
for count in 1..<frame("payload", 32).len:
  var r = initFrameReader(32)
  r.feed(frame("payload", 32)[0..<count], proc(body: string) = discard)
  try:
    r.finish()
    doAssert false
  except ValueError: discard
block oversized:
  var r = initFrameReader(4)
  try:
    r.feed("\xff\xff\xff\xff", proc(body: string) = doAssert false)
    doAssert false
  except ValueError: discard
  try:
    r.feed("", proc(body: string) = discard)
    doAssert false
  except ValueError: discard
for limit in [0, -1]:
  try:
    discard initFrameReader(limit)
    doAssert false
  except ValueError: discard
try:
  discard frame("12345", 4)
  doAssert false
except ValueError: discard
block exactLimitAndRecovery:
  let full = frame("abcd", 4)
  doAssert full == "\0\0\0\4abcd"
  var r = initFrameReader(4)
  var got: seq[string]
  r.feed(full & frame("", 4) & full, proc(body: string) = got.add body)
  r.finish()
  doAssert got == @["abcd", "", "abcd"]

block invalidReaders:
  var uninitialized: FrameReader
  try:
    uninitialized.feed("", proc(body: string) = discard)
    doAssert false
  except ValueError: discard
  var r = initFrameReader(4)
  try:
    r.feed("", nil)
    doAssert false
  except ValueError: discard
  var got = ""
  r.feed(frame("ok", 4), proc(body: string) = got = body)
  r.finish()
  doAssert got == "ok"

echo "gateway framing checks passed"
