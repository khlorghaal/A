## Test map: missing/present/nil distinction; expansion, overwrite, delete and clear.
import std/[tables, random]
import ../src/hmap

var m = initHMap[int32, string](1)
doAssert not m.get(1'i32).present
for i in 0'i32..<200'i32: m[i] = $i
doAssert m.len == 200
for i in 0'i32..<200'i32: doAssert m[i] == $i
m[7'i32] = "seven"
doAssert m.len == 200 and m[7'i32] == "seven"
doAssert m.get(7'i32).present and m.get(7'i32).value == "seven"
for i in 0'i32..<200'i32:
  doAssert m.del(i)
  doAssert not m.contains(i)
  doAssert not m.del(i)
doAssert m.len == 0
m[4'i32] = "four"
m.clear()
doAssert m.len == 0 and not m.contains(4'i32)
doAssert not m.get(4'i32).present

var pointers = initHMap[int32, pointer]()
pointers[1'i32] = nil
doAssert pointers.get(1'i32).present and pointers.get(1'i32).value == nil
doAssert not pointers.get(2'i32).present

# Interleave mutations and compare the public view against a standard table.
block mixedOperations:
  var rng = initRand(0xA517)
  var actual = initHMap[int32, int](1)
  var expected = initTable[int32, int]()
  for step in 0..<4000:
    let key = int32(rng.rand(127) - 64)
    case rng.rand(99)
    of 0..59:
      let value = rng.rand(100000)
      actual[key] = value
      expected[key] = value
    of 60..98:
      let existed = expected.hasKey(key)
      doAssert actual.del(key) == existed
      expected.del(key)
    else:
      actual.clear()
      expected.clear()
    doAssert actual.len == expected.len
    for k in -64'i32..63'i32:
      let found = actual.get(k)
      doAssert found.present == expected.hasKey(k)
      if found.present: doAssert found.value == expected[k]
    var seen = initTable[int32, int]()
    for k, value in actual.pairs:
      doAssert not seen.hasKey(k)
      seen[k] = value
    doAssert seen == expected

echo "doot hash map checks passed"
